import AppKit
import DexBarCore
import Foundation
import Observation

@MainActor
@Observable
public final class DexStore {
    public var device: PhoneDevice?
    public var apps: [PhoneApp] = []
    public var pinnedPackages: [String] = []
    public var customNames: [String: String] = [:]
    public var runningPackages: Set<String> = []
    public var runningCount: Int = 0
    public var icons: [String: NSImage] = [:]

    public var searchText: String = ""
    public var settings: AppSettings
    public var isLoadingApps: Bool = false
    public var statusMessage: String?
    public var metrics: DeviceMetrics?
    public var networkTraffic: NetworkTrafficMetrics?
    public var isTogglingScreen: Bool = false
    public var isTogglingSleep: Bool = false
    public var isForceLandscapeEnabled: Bool = false
    public var isTogglingLandscape: Bool = false
    public var usbTetheringStatus: UsbProxyStatus = .inactive
    public var sharedPhoneNetworkType: PhoneNetworkType = .unknown
    public var isTogglingUsbTethering: Bool = false
    public var isSystemAwake: Bool = true
    public var isRefreshingMetrics: Bool = false
    public var isCapturingScreenshot: Bool = false
    public var cacheStats: CacheStats = CacheStats(itemCount: 0, totalBytes: 0)
    public var notificationAuthStatus: MacNotificationAuthStatus = .unknown

    public let maxPinnedCount = GuiState.maxPinnedCount
    public let fileTransferStore: FileTransferStore

    public var isSystemAsleep: Bool {
        !isSystemAwake
    }

    private let tools: DexToolPaths
    private let configBridge: ConfigBridge
    private let adbService: AdbService
    private let displayPowerService: ScrcpyDisplayPowerService
    private let clipboardSyncService: ClipboardSyncService
    private let smsMonitorService: SmsMonitorService
    private let notificationService: MacNotificationService
    private let usbTetheringService: UsbTetheringService
    private let screenshotService: ScreenshotTransferService
    private let launcher: ScrcpyLauncher
    private let iconExtractor: ApkIconExtractor
    private var packageVirtualDisplayIDs: [String: Int] = [:]
    private var pollTask: Task<Void, Never>?
    private var fastPollTask: Task<Void, Never>?
    private var unlockWatchTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var screenSleepObserver: NSObjectProtocol?
    private var screenWakeObserver: NSObjectProtocol?
    private var appActivateObserver: NSObjectProtocol?
    private var savedInputSourceID: String?
    private var isPhoneWindowFocused = false
    private struct SavedPhoneRotation: Equatable {
        let serial: String
        let state: PhoneRotationState
    }

    private var lastLoadedSerial: String?
    private var lastCpuSample: CpuSample?
    private var lastNetworkSample: NetworkTrafficSample?
    private var trafficRecords: [String: DeviceTrafficRecord] = [:]
    private var isPopoverVisible = false
    private var isShuttingDown = false
    private var savedPhoneRotation: SavedPhoneRotation?
    private var rotationOperationTask: Task<Void, Never>?
    private var autoUsbTetheringHandledSerial: String?
    private var lastConnectedTransportID: String?
    private var consecutiveTunnelHealthFailures: Int = 0

    public init() {
        let tools = DexToolPaths.detect()
        self.tools = tools
        self.configBridge = ConfigBridge(configDir: tools.configDir)
        self.adbService = AdbService(tools: tools)
        let powerService = ScrcpyDisplayPowerService(tools: tools)
        self.displayPowerService = powerService
        self.clipboardSyncService = ClipboardSyncService(controlService: powerService)
        self.smsMonitorService = SmsMonitorService(tools: tools)
        self.notificationService = MacNotificationService()
        self.usbTetheringService = UsbTetheringService(tools: tools)
        self.screenshotService = ScreenshotTransferService(tools: tools)
        self.launcher = ScrcpyLauncher(tools: tools)
        self.iconExtractor = ApkIconExtractor(tools: tools)
        self.fileTransferStore = FileTransferStore(tools: tools, configBridge: configBridge)
        self.settings = configBridge.loadSettings()

        let gui = configBridge.loadGuiState()
        self.pinnedPackages = Array(gui.pinnedPackages.prefix(maxPinnedCount))
        self.customNames = gui.customNames
        self.trafficRecords = configBridge.loadTrafficRecords()

        refreshCacheStats()
        configureSmsNotifications()
        observeSystemWake()
        observeWindowFocusForInputSource()
        startPolling()
    }

    private func observeSystemWake() {
        let nc = NSWorkspace.shared.notificationCenter
        wakeObserver = nc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.pollConnectionLightweight()
                self?.syncClipboardState()
                self?.syncSmsMonitorState()
            }
        }
        sleepObserver = nc.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.handleMacWillSleep()
            }
        }
        screenSleepObserver = nc.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.handleMacScreenDidSleep()
            }
        }
        screenWakeObserver = nc.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncClipboardState()
            }
        }
    }

    private func handleMacWillSleep() async {
        fastPollTask?.cancel()
        fastPollTask = nil
        unlockWatchTask?.cancel()
        unlockWatchTask = nil

        if launcher.runningCount() > 0 {
            launcher.stopAll()
            runningPackages.removeAll()
            runningCount = 0
            if let serial = device?.serial {
                await handleAllSessionsClosed(serial: serial, allowAutoSleep: true)
            }
        }
        await stopUsbTethering(silent: true)
        await smsMonitorService.updateState(serial: nil, enabled: false) { _ in }
        await displayPowerService.disconnect()
    }

    private func handleMacScreenDidSleep() async {
        fastPollTask?.cancel()
        fastPollTask = nil
        // When no scrcpy window is open and Mac display turns off, disconnect the idle
        // control channel so the phone can enter deep Doze without a lingering app_process.
        if launcher.runningCount() == 0 {
            await displayPowerService.disconnect()
        }
    }

    private func observeWindowFocusForInputSource() {
        appActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            Task { @MainActor [weak self] in
                self?.handleActivatedApplication(app)
            }
        }
    }

    private func handleActivatedApplication(_ app: NSRunningApplication) {
        let isPhone = launcher.isPhoneWindowApp(app)
        if isPhone {
            guard settings.autoSwitchAsciiInput else { return }
            if !isPhoneWindowFocused {
                isPhoneWindowFocused = true
                if savedInputSourceID == nil {
                    savedInputSourceID = MacInputSourceService.switchToAsciiIfNeeded()
                }
            }
        } else if isPhoneWindowFocused {
            isPhoneWindowFocused = false
            restoreSavedInputSourceIfNeeded()
        }
    }

    // MARK: - Cross-Device Screenshots

    public func captureMacScreenshotToPhone(mode: MacScreenshotMode = .selection) {
        guard let dev = device else {
            showTransientStatus("未检测到已连接的手机")
            ScreenshotToastHUD.show(title: "未检测到已连接的手机", isError: true)
            return
        }
        guard !isCapturingScreenshot else { return }

        let serial = dev.serial
        isCapturingScreenshot = true
        // Hide the MenuBarExtra popover briefly so it does not obstruct screen/window selection.
        NSApp.keyWindow?.orderOut(nil)

        Task { [weak self] in
            guard let self else { return }
            defer { self.isCapturingScreenshot = false }
            try? await Task.sleep(nanoseconds: 150_000_000)
            do {
                let result = try await self.screenshotService.captureMacToPhoneFolder(
                    serial: serial,
                    mode: mode
                )
                let fileName = URL(fileURLWithPath: result.remotePath).lastPathComponent
                NSSound(named: "Glass")?.play()
                ScreenshotToastHUD.show(
                    title: "截图已发送到手机",
                    subtitle: "Download/dexbar/screenshots/\(fileName)"
                )
                self.showTransientStatus("已保存截图到手机 Download/dexbar/screenshots")
                _ = await self.notificationService.deliverStatusNotification(
                    title: "截图已发送到手机",
                    body: "已保存到 Download/dexbar/screenshots/\(fileName)"
                )
            } catch ScreenshotTransferError.cancelled {
                // User pressed Esc to cancel selection; no error toast needed.
            } catch {
                NSSound(named: "Basso")?.play()
                ScreenshotToastHUD.show(
                    title: "截屏发送失败",
                    subtitle: error.localizedDescription,
                    isError: true
                )
                self.showTransientStatus(error.localizedDescription)
            }
        }
    }

    public func captureMacScreenshotAndSend(to app: PhoneApp, mode: MacScreenshotMode = .selection) {
        guard let dev = device else {
            showTransientStatus("未检测到已连接的手机")
            ScreenshotToastHUD.show(title: "未检测到已连接的手机", isError: true)
            return
        }
        guard !isCapturingScreenshot else { return }

        let serial = dev.serial
        let displayID = packageVirtualDisplayIDs[app.packageName]
        isCapturingScreenshot = true
        NSApp.keyWindow?.orderOut(nil)

        Task { [weak self] in
            guard let self else { return }
            defer { self.isCapturingScreenshot = false }
            try? await Task.sleep(nanoseconds: 150_000_000)
            do {
                _ = try await self.screenshotService.captureMacAndSendToPhoneApp(
                    serial: serial,
                    packageName: app.packageName,
                    displayID: displayID,
                    mode: mode
                )
                NSSound(named: "Glass")?.play()
                ScreenshotToastHUD.show(
                    title: "已发送截图到「\(app.displayName)」",
                    subtitle: "同时保存在 Download/dexbar/screenshots"
                )
                self.showTransientStatus("已发送截图到「\(app.displayName)」")
                _ = await self.notificationService.deliverStatusNotification(
                    title: "已发送截图到「\(app.displayName)」",
                    body: "同时保存在手机 Download/dexbar/screenshots"
                )
            } catch ScreenshotTransferError.cancelled {
                // User pressed Esc to cancel selection; no error toast needed.
            } catch {
                NSSound(named: "Basso")?.play()
                ScreenshotToastHUD.show(
                    title: "截屏发送失败",
                    subtitle: error.localizedDescription,
                    isError: true
                )
                self.showTransientStatus(error.localizedDescription)
            }
        }
    }

    private func restoreSavedInputSourceIfNeeded() {
        if let saved = savedInputSourceID {
            savedInputSourceID = nil
            MacInputSourceService.restoreInputSource(id: saved)
        }
    }

    public var pinnedApps: [PhoneApp] {
        let map = Dictionary(uniqueKeysWithValues: apps.map { ($0.packageName, $0) })
        return pinnedPackages.compactMap { pkg in
            if let existing = map[pkg] { return existing }
            return PhoneApp(
                packageName: pkg,
                englishName: "",
                customName: customNames[pkg] ?? ConfigBridge.builtInChineseNames[pkg],
                isSystem: false
            )
        }
    }

    public var filteredApps: [PhoneApp] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return apps }
        return apps.filter { $0.matches(query: q) }
    }

    /// Background connection poll: queries local `adb devices -l` (zero phone-side shell calls),
    /// and performs lightweight tunnel health checks while USB network sharing is active.
    /// Polls every 3s while disconnected or sharing USB network, and every 10s when idle connected.
    public func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            await self?.refreshDevice(loadAppsIfNeeded: true)
            while !Task.isCancelled {
                let needsFastCheck = (self?.device == nil) || (self?.usbTetheringStatus.isActive == true)
                let delayNs: UInt64 = needsFastCheck ? 3_000_000_000 : 10_000_000_000
                try? await Task.sleep(nanoseconds: delayNs)
                if Task.isCancelled { break }
                await self?.pollConnectionLightweight()
            }
        }
    }

    private func syncClipboardState() {
        clipboardSyncService.updateState(
            serial: device?.serial,
            mode: settings.clipboardSyncMode,
            isSystemAwake: isSystemAwake
        )
    }

    private func configureSmsNotifications() {
        notificationService.configureIfSupported()
        notificationService.onOpenSmsApp = { [weak self] packageName in
            self?.openSmsApp(packageName: packageName)
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.settings.smsNotificationEnabled {
                _ = await self.notificationService.requestAuthorizationIfNeeded()
            } else {
                _ = await self.notificationService.refreshAuthorizationStatus()
            }
            self.notificationAuthStatus = self.notificationService.authorizationStatus
        }
    }

    private func syncSmsMonitorState() {
        let serial = device?.serial
        let enabled = settings.smsNotificationEnabled && !isShuttingDown
        let monitor = smsMonitorService
        Task { [weak self] in
            await monitor.updateState(serial: serial, enabled: enabled) { [weak self] messages in
                Task { @MainActor [weak self] in
                    guard let self, self.settings.smsNotificationEnabled, !self.isShuttingDown else { return }
                    for msg in messages {
                        _ = await self.notificationService.deliverSmsNotification(msg)
                    }
                    self.notificationAuthStatus = self.notificationService.authorizationStatus
                }
            }
        }
    }

    public func refreshNotificationAuthStatus() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.notificationAuthStatus = await self.notificationService.refreshAuthorizationStatus()
        }
    }

    public func openSystemNotificationSettings() {
        notificationService.openSystemNotificationSettings()
    }

    public func sendTestSmsNotification() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let pkg: String
            if let serial = self.device?.serial {
                pkg = await self.smsMonitorService.resolveDefaultSmsPackage(serial: serial)
            } else {
                pkg = SmsNotificationParser.defaultFallbackSmsPackage
            }
            let sent = await self.notificationService.deliverTestSmsNotification(packageName: pkg)
            self.notificationAuthStatus = self.notificationService.authorizationStatus
            if sent {
                self.showTransientStatus("已发送测试短信提醒，点击通知可打开短信应用")
            } else if self.notificationAuthStatus == .denied {
                self.showTransientStatus("未开启通知权限，请在系统设置中允许 DexBar 通知")
            } else {
                self.showTransientStatus("请通过 DexBar.app 运行以使用系统通知")
            }
        }
    }

    public func openSmsApp(packageName: String? = nil) {
        guard let dev = device else {
            showTransientStatus("未检测到已连接的手机")
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let resolvedPkg: String
            if let packageName, !packageName.isEmpty {
                resolvedPkg = packageName
            } else {
                resolvedPkg = await self.smsMonitorService.resolveDefaultSmsPackage(serial: dev.serial)
            }

            let targetApp: PhoneApp
            if let existing = self.apps.first(where: { $0.packageName == resolvedPkg }) {
                targetApp = existing
            } else if let knownInstalled = self.apps.first(where: { SmsNotificationParser.knownSmsPackages.contains($0.packageName) }) {
                targetApp = knownInstalled
            } else {
                targetApp = PhoneApp(
                    packageName: resolvedPkg,
                    englishName: "Messages",
                    customName: self.customNames[resolvedPkg] ?? ConfigBridge.builtInChineseNames[resolvedPkg] ?? "信息",
                    isSystem: true
                )
            }
            self.launchApp(targetApp)
        }
    }

    private func pollConnectionLightweight() async {
        let connected = await adbService.detectConnectedDevice()
        guard let conn = connected else {
            if device != nil || usbTetheringStatus != .inactive {
                device = nil
                lastLoadedSerial = nil
                lastConnectedTransportID = nil
                consecutiveTunnelHealthFailures = 0
                lastCpuSample = nil
                metrics = nil
                resetNetworkTrafficState()
                savedPhoneRotation = nil
                autoUsbTetheringHandledSerial = nil
                fileTransferStore.syncDevice(nil)
                syncClipboardState()
                syncSmsMonitorState()
                await stopUsbTethering(silent: true)
                await displayPowerService.disconnect()
            }
            return
        }

        let connectionChanged =
            device?.serial != conn.serial ||
            device?.transport != conn.transport ||
            (conn.transportID != nil && lastConnectedTransportID != nil && lastConnectedTransportID != conn.transportID)

        if connectionChanged {
            let shouldRebuildTethering =
                device?.serial == conn.serial &&
                conn.transport == .usb &&
                usbTetheringStatus.isActive
            lastConnectedTransportID = conn.transportID
            consecutiveTunnelHealthFailures = 0
            await refreshDevice(loadAppsIfNeeded: true)
            if shouldRebuildTethering,
               device?.serial == conn.serial,
               device?.transport == .usb,
               !isTogglingUsbTethering {
                setUsbTetheringEnabled(true, isAuto: true, forceRestart: true)
            }
            return
        }

        if lastConnectedTransportID == nil, let tid = conn.transportID {
            lastConnectedTransportID = tid
        }

        // Runtime end-to-end health check while USB network sharing is active:
        // catches silent `adb forward` loss or dead phone-side proxy and auto-recovers.
        if case .active(let localPort, _, _, _) = usbTetheringStatus,
           conn.transport == .usb,
           !isTogglingUsbTethering {
            let healthy = await usbTetheringService.isTunnelHealthy(serial: conn.serial, localPort: localPort)
            if healthy {
                consecutiveTunnelHealthFailures = 0
            } else {
                consecutiveTunnelHealthFailures += 1
                if consecutiveTunnelHealthFailures >= 2,
                   device?.serial == conn.serial,
                   device?.transport == .usb,
                   usbTetheringStatus.isActive,
                   !isTogglingUsbTethering {
                    consecutiveTunnelHealthFailures = 0
                    setUsbTetheringEnabled(true, isAuto: true, forceRestart: true)
                }
            }
        }
    }

    public func refreshDevice(loadAppsIfNeeded: Bool = false) async {
        let conn = await adbService.detectConnectedDevice()
        let detected = await adbService.detectDevice()
        self.device = detected
        fileTransferStore.syncDevice(detected)

        if let detected {
            if conn?.serial == detected.serial {
                lastConnectedTransportID = conn?.transportID
            }
            if !isTogglingSleep {
                isSystemAwake = detected.isSystemAwake
            }
            syncClipboardState()
            syncSmsMonitorState()
            if lastLoadedSerial != detected.serial {
                lastCpuSample = nil
                metrics = nil
                resetNetworkTrafficState()
                if savedPhoneRotation?.serial != detected.serial {
                    savedPhoneRotation = nil
                }
                if settings.homeLayout.showNetworkTraffic {
                    let serial = detected.serial
                    prepareTrafficRecordForDevice(serial: serial)
                    Task { [weak self] in
                        guard let self else { return }
                        if let sample = await self.adbService.fetchNetworkTrafficSample(serial: serial),
                           self.device?.serial == serial,
                           self.lastNetworkSample == nil {
                            self.ingestNetworkSample(sample, for: serial)
                        }
                    }
                }
            }
            if loadAppsIfNeeded && (lastLoadedSerial != detected.serial || apps.isEmpty) {
                await refreshApps(for: detected)
            }
            if detected.transport == .usb {
                maybeAutoStartUsbTethering(for: detected)
            } else {
                autoUsbTetheringHandledSerial = nil
                await stopUsbTethering(silent: true)
            }
        } else {
            lastLoadedSerial = nil
            lastConnectedTransportID = nil
            consecutiveTunnelHealthFailures = 0
            lastCpuSample = nil
            metrics = nil
            resetNetworkTrafficState()
            savedPhoneRotation = nil
            autoUsbTetheringHandledSerial = nil
            syncClipboardState()
            syncSmsMonitorState()
            await stopUsbTethering(silent: true)
            await displayPowerService.disconnect()
        }
    }

    public func refreshApps(for targetDevice: PhoneDevice? = nil) async {
        guard let dev = targetDevice ?? device else { return }
        guard !isLoadingApps else { return }
        isLoadingApps = true
        defer { isLoadingApps = false }

        let cachedLabels = await iconExtractor.cachedAppLabels()
        let fetched = await adbService.fetchApps(
            serial: dev.serial,
            customNames: customNames,
            cachedAppNames: cachedLabels
        )
        self.apps = fetched
        self.lastLoadedSerial = dev.serial

        if pinnedPackages.isEmpty {
            let defaultSeedCount = 5
            let preferredDefaults = [
                "com.tencent.mm",
                "tv.danmaku.bili",
                "com.android.chrome",
                "com.tencent.mobileqq",
                "com.autonavi.minimap",
                "com.google.android.youtube"
            ]
            let installedSet = Set(fetched.map(\.packageName))
            var seeded = preferredDefaults.filter { installedSet.contains($0) }
            if seeded.count < defaultSeedCount {
                let extra = fetched
                    .filter { !$0.isSystem && !seeded.contains($0.packageName) }
                    .prefix(defaultSeedCount - seeded.count)
                    .map(\.packageName)
                seeded.append(contentsOf: extra)
            }
            if !seeded.isEmpty {
                pinnedPackages = Array(seeded.prefix(min(defaultSeedCount, maxPinnedCount)))
                persistGuiState()
            }
        }

        await preloadCachedIcons()
        scheduleIconExtraction(for: dev)
    }

    public func setPopoverVisible(_ visible: Bool) {
        isPopoverVisible = visible
        restartFastPollIfNeeded()
    }

    private func restartFastPollIfNeeded() {
        fastPollTask?.cancel()
        fastPollTask = nil

        guard isPopoverVisible else { return }
        let intervalSec = settings.refreshIntervalSeconds
        fastPollTask = Task { [weak self] in
            guard let self else { return }
            if self.device == nil {
                await self.refreshDevice(loadAppsIfNeeded: true)
            }
            await self.syncLiveSnapshot()
            // `0` means manual refresh only: fetch once on open, then wait for user click.
            guard intervalSec > 0 else { return }
            let safeInterval = max(2, intervalSec)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(safeInterval) * 1_000_000_000)
                if Task.isCancelled { break }
                await self.syncLiveSnapshot()
            }
        }
    }

    public func manualRefreshMetrics() {
        guard device != nil, !isRefreshingMetrics else { return }
        isRefreshingMetrics = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isRefreshingMetrics = false }
            await self.syncLiveSnapshot()
        }
    }

    private func resetNetworkTrafficState() {
        lastNetworkSample = nil
        networkTraffic = nil
    }

    private func prepareTrafficRecordForDevice(serial: String, now: Date = Date()) {
        var record = trafficRecords[serial] ?? DeviceTrafficRecord(at: now)
        let rolled = record.rolloverIfNeeded(at: now)
        trafficRecords[serial] = record
        if rolled {
            configBridge.saveTrafficRecords(trafficRecords)
        }
        networkTraffic = NetworkTrafficMetrics(
            downloadBytesPerSec: nil,
            uploadBytesPerSec: nil,
            daily: record.daily,
            monthly: record.monthly,
            dayKey: record.dayKey,
            monthKey: record.monthKey
        )
    }

    private func ingestNetworkSample(_ sample: NetworkTrafficSample, for serial: String) {
        var record = trafficRecords[serial] ?? DeviceTrafficRecord(at: sample.timestamp)
        let rolled = record.rolloverIfNeeded(at: sample.timestamp)

        var downSpeed: Double?
        var upSpeed: Double?
        var hasDelta = false

        if let prev = lastNetworkSample {
            let dWifi = sample.wifi.delta(since: prev.wifi)
            let dCell = sample.cellular.delta(since: prev.cellular)
            let dOther = sample.other.delta(since: prev.other)
            let dTotal = dWifi.adding(dCell).adding(dOther)
            if dTotal.totalBytes > 0 {
                record.recordDelta(wifi: dWifi, cellular: dCell, other: dOther, at: sample.timestamp)
                hasDelta = true
            }

            let dt = sample.timestamp.timeIntervalSince(prev.timestamp)
            let maxSpeedWindow: TimeInterval = settings.refreshIntervalSeconds > 0
                ? max(Double(settings.refreshIntervalSeconds) * 3.0, 20.0)
                : 3600.0
            if dt >= 0.2 && dt <= maxSpeedWindow {
                downSpeed = Double(dTotal.rxBytes) / dt
                upSpeed = Double(dTotal.txBytes) / dt
            }
        }

        lastNetworkSample = sample
        trafficRecords[serial] = record
        if hasDelta || rolled {
            configBridge.saveTrafficRecords(trafficRecords)
        }
        networkTraffic = NetworkTrafficMetrics(
            downloadBytesPerSec: downSpeed,
            uploadBytesPerSec: upSpeed,
            daily: record.daily,
            monthly: record.monthly,
            dayKey: record.dayKey,
            monthKey: record.monthKey
        )
    }

    public func syncLiveSnapshot() async {
        guard let dev = device else { return }
        let includeMetrics = settings.homeLayout.hasVisibleMetrics
        let includeTraffic = settings.homeLayout.showNetworkTraffic
        if !includeMetrics {
            lastCpuSample = nil
            metrics = nil
        }
        if !includeTraffic {
            resetNetworkTrafficState()
        }
        let snapshot = await adbService.fetchLiveSnapshot(
            serial: dev.serial,
            previousCpuSample: lastCpuSample,
            includeMetrics: includeMetrics,
            includeNetworkTraffic: includeTraffic
        )
        guard device?.serial == dev.serial else { return }
        lastCpuSample = snapshot.cpuSample
        if !isTogglingSleep {
            isSystemAwake = snapshot.isSystemAwake
            syncClipboardState()
        }
        if !isTogglingScreen && !isTogglingSleep && device?.isScreenOn != snapshot.isScreenOn {
            device?.isScreenOn = snapshot.isScreenOn
        }
        if let battery = snapshot.batteryLevel, device?.batteryLevel != battery {
            device?.batteryLevel = battery
        }
        if includeMetrics && snapshot.metrics.hasAnyValue {
            let cpu = snapshot.metrics.cpuPercent ?? metrics?.cpuPercent
            metrics = DeviceMetrics(
                cpuPercent: cpu,
                memoryUsedMB: snapshot.metrics.memoryUsedMB,
                memoryTotalMB: snapshot.metrics.memoryTotalMB,
                memoryPercent: snapshot.metrics.memoryPercent,
                temperatureCelsius: snapshot.metrics.temperatureCelsius
            )
        }
        if includeTraffic, let sample = snapshot.networkSample {
            ingestNetworkSample(sample, for: dev.serial)
        }
    }

    // MARK: - Settings

    public func updateSettings(_ mutate: (inout AppSettings) -> Void) {
        let oldInterval = settings.refreshIntervalSeconds
        let oldShowMetrics = settings.homeLayout.hasVisibleMetrics
        let oldShowTraffic = settings.homeLayout.showNetworkTraffic
        let oldAutoTether = settings.autoUsbTethering
        let oldUseVpn = settings.usbTetheringUsePhoneVpn
        let oldAutoProxy = settings.autoConfigureSystemProxy
        let oldProxyPort = settings.usbProxyPort
        let oldSmsEnabled = settings.smsNotificationEnabled
        mutate(&settings)
        configBridge.saveSettings(settings, pinnedPackages: pinnedPackages, customNames: customNames)
        syncClipboardState()
        if !oldSmsEnabled && settings.smsNotificationEnabled {
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.notificationService.requestAuthorizationIfNeeded()
                self.notificationAuthStatus = self.notificationService.authorizationStatus
            }
        }
        syncSmsMonitorState()
        if isPopoverVisible && (
            oldInterval != settings.refreshIntervalSeconds ||
            oldShowMetrics != settings.homeLayout.hasVisibleMetrics ||
            oldShowTraffic != settings.homeLayout.showNetworkTraffic
        ) {
            restartFastPollIfNeeded()
        }
        if !oldAutoTether && settings.autoUsbTethering,
           let dev = device, dev.transport == .usb, !usbTetheringStatus.isActive, !isTogglingUsbTethering {
            autoUsbTetheringHandledSerial = dev.serial
            setUsbTetheringEnabled(true, isAuto: true)
        } else if usbTetheringStatus.isActive && (
            oldUseVpn != settings.usbTetheringUsePhoneVpn ||
            oldAutoProxy != settings.autoConfigureSystemProxy ||
            oldProxyPort != settings.usbProxyPort
        ) {
            setUsbTetheringEnabled(true, isAuto: false, forceRestart: true)
        }
    }

    public func resetSettings() {
        settings = AppSettings()
        configBridge.saveSettings(settings, pinnedPackages: pinnedPackages, customNames: customNames)
        syncClipboardState()
        syncSmsMonitorState()
        if isPopoverVisible {
            restartFastPollIfNeeded()
        }
    }

    // MARK: - Cache Management

    public func refreshCacheStats() {
        let iconDir = tools.iconCacheDir
        let wrapperDir = tools.wrapperCacheDir
        Task { [weak self] in
            let stats = await Task.detached(priority: .utility) {
                AppWrapperBuilder.cacheStats(iconCacheDir: iconDir, wrapperCacheDir: wrapperDir)
            }.value
            self?.cacheStats = stats
        }
    }

    public func clearCaches() {
        let iconDir = tools.iconCacheDir
        let wrapperDir = tools.wrapperCacheDir
        icons.removeAll()
        fileTransferStore.clearThumbnailCache()
        Task { [weak self] in
            let stats = await Task.detached(priority: .utility) {
                AppWrapperBuilder.clearCaches(iconCacheDir: iconDir, wrapperCacheDir: wrapperDir)
                return AppWrapperBuilder.cacheStats(iconCacheDir: iconDir, wrapperCacheDir: wrapperDir)
            }.value
            self?.cacheStats = stats
        }
    }

    // MARK: - USB Network Sharing (ADB Tunnel Proxy)

    public func toggleUsbTethering() {
        if usbTetheringStatus.isActive {
            setUsbTetheringEnabled(false)
        } else {
            setUsbTetheringEnabled(true)
        }
    }

    public func setUsbTetheringEnabled(_ enabled: Bool, isAuto: Bool = false, forceRestart: Bool = false) {
        guard let dev = device else {
            if !isAuto { showTransientStatus("未检测到已连接的手机") }
            return
        }
        guard dev.transport == .usb else {
            if !isAuto { showTransientStatus("网络共享仅支持有线 USB 连接") }
            return
        }
        guard !isTogglingUsbTethering else { return }

        if !enabled {
            autoUsbTetheringHandledSerial = dev.serial
            isTogglingUsbTethering = true
            Task { [weak self] in
                guard let self else { return }
                await self.stopUsbTethering(silent: isAuto)
                self.isTogglingUsbTethering = false
            }
            return
        }

        if usbTetheringStatus.isActive && !forceRestart { return }
        autoUsbTetheringHandledSerial = dev.serial
        isTogglingUsbTethering = true
        usbTetheringStatus = .starting
        sharedPhoneNetworkType = .unknown

        let serial = dev.serial
        let port = max(1024, min(65535, settings.usbProxyPort))
        let useVpn = settings.usbTetheringUsePhoneVpn
        let autoProxy = settings.autoConfigureSystemProxy

        Task { [weak self] in
            guard let self else { return }
            do {
                let status = try await self.usbTetheringService.start(
                    serial: serial,
                    localPort: port,
                    usePhoneVpn: useVpn,
                    configureSystemProxy: autoProxy,
                    onNetworkTypeChange: { [weak self] networkType in
                        Task { @MainActor [weak self] in
                            guard let self,
                                  self.device?.serial == serial,
                                  self.usbTetheringStatus.isActive || self.usbTetheringStatus.isStarting else {
                                return
                            }
                            self.sharedPhoneNetworkType = networkType
                        }
                    }
                ) { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.usbTetheringStatus.isActive || self.usbTetheringStatus.isStarting else {
                            return
                        }
                        self.usbTetheringStatus = .inactive
                        self.sharedPhoneNetworkType = .unknown
                        self.isTogglingUsbTethering = false
                        self.consecutiveTunnelHealthFailures = 0
                        if !self.isShuttingDown {
                            self.showTransientStatus("有线网络共享已断开，已还原系统代理")
                        }
                    }
                }
                guard self.device?.serial == serial, self.device?.transport == .usb else {
                    await self.usbTetheringService.stop()
                    self.usbTetheringStatus = .inactive
                    self.sharedPhoneNetworkType = .unknown
                    self.isTogglingUsbTethering = false
                    self.consecutiveTunnelHealthFailures = 0
                    return
                }
                self.usbTetheringStatus = status
                self.isTogglingUsbTethering = false
                self.consecutiveTunnelHealthFailures = 0
                let vpnLabel = useVpn ? "含手机 VPN" : "绕过 VPN 直连"
                if case .active(_, _, let sysApplied, _) = status, sysApplied {
                    self.showTransientStatus("已共享手机网络（127.0.0.1:\(port) · \(vpnLabel)）")
                } else {
                    self.showTransientStatus("本地代理已就绪：127.0.0.1:\(port)（\(vpnLabel)）")
                }
            } catch {
                self.usbTetheringStatus = .inactive
                self.sharedPhoneNetworkType = .unknown
                self.isTogglingUsbTethering = false
                if !self.isShuttingDown {
                    self.showTransientStatus("共享手机网络失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func maybeAutoStartUsbTethering(for dev: PhoneDevice) {
        guard settings.autoUsbTethering,
              dev.transport == .usb,
              autoUsbTetheringHandledSerial != dev.serial,
              !usbTetheringStatus.isActive,
              !isTogglingUsbTethering else {
            return
        }
        autoUsbTetheringHandledSerial = dev.serial
        setUsbTetheringEnabled(true, isAuto: true)
    }

    private func stopUsbTethering(silent: Bool) async {
        let wasActive = usbTetheringStatus != .inactive
        await usbTetheringService.stop()
        usbTetheringStatus = .inactive
        sharedPhoneNetworkType = .unknown
        if wasActive && !silent && !isShuttingDown {
            showTransientStatus("已关闭有线网络共享并还原系统代理")
        }
    }

    // MARK: - Sleep (System Deep Sleep) & Physical Display Power (Cmd+O)

    public func setSystemAsleep(_ asleep: Bool) {
        guard let dev = device, !isTogglingSleep else { return }
        isTogglingSleep = true
        isSystemAwake = !asleep
        device?.isScreenOn = !asleep

        Task { [weak self] in
            guard let self else { return }
            if asleep {
                await self.adbService.sleepScreen(serial: dev.serial)
                self.syncClipboardState()
            } else {
                await self.adbService.wakeScreen(serial: dev.serial)
                self.syncClipboardState()
            }
            try? await Task.sleep(nanoseconds: 450_000_000)
            self.isTogglingSleep = false
            await self.syncLiveSnapshot()
        }
    }

    public func toggleScreenPower() {
        guard let dev = device else { return }
        setScreenOn(!dev.isScreenOn)
    }

    public func setScreenOn(_ on: Bool) {
        guard let dev = device, !isTogglingScreen else { return }
        let previousState = dev.isScreenOn
        let previousAwake = isSystemAwake
        isTogglingScreen = true
        device?.isScreenOn = on
        if on && !isSystemAwake {
            isSystemAwake = true
            syncClipboardState()
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                if on && !previousAwake {
                    await self.adbService.wakeScreen(serial: dev.serial)
                }
                try await self.displayPowerService.setDisplayPower(serial: dev.serial, on: on)
            } catch {
                self.device?.isScreenOn = previousState
                self.isSystemAwake = previousAwake
                self.syncClipboardState()
                self.isTogglingScreen = false
                self.showTransientStatus(error.localizedDescription)
                return
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
            self.isTogglingScreen = false
            await self.syncLiveSnapshot()
        }
    }

    // MARK: - App & DeX Launch

    public func setForceLandscape(_ enabled: Bool) {
        guard !isTogglingLandscape else { return }
        isForceLandscapeEnabled = enabled
        guard device != nil else { return }

        let targets = launcher.activeAppSessions().filter { $0.isLandscape != enabled }
        guard !targets.isEmpty else { return }

        isTogglingLandscape = true
        for session in targets {
            launchApp(
                session.app,
                landscape: enabled,
                forceRestart: false,
                replaceRunning: true
            )
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            self?.isTogglingLandscape = false
        }
    }

    public func launchApp(
        _ app: PhoneApp,
        landscape: Bool? = nil,
        forceRestart: Bool? = nil,
        replaceRunning: Bool = false
    ) {
        guard let dev = device else {
            showTransientStatus("未检测到已连接的手机")
            return
        }
        let effectiveLandscape = landscape ?? isForceLandscapeEnabled

        Task { [weak self] in
            guard let self else { return }
            if !self.isSystemAwake {
                await self.adbService.wakeScreen(serial: dev.serial)
                self.isSystemAwake = true
                self.device?.isScreenOn = true
                self.syncClipboardState()
                try? await Task.sleep(nanoseconds: 300_000_000)
            }

            let iconURL = await self.iconExtractor.cachedIconPath(for: app.packageName)
            let existingIconURL = FileManager.default.fileExists(atPath: iconURL.path) ? iconURL : nil
            let serial = dev.serial
            let locked = await self.adbService.isDeviceLocked(serial: serial)
            if locked {
                await self.ensurePhysicalScreen(serial: serial, on: true)
            }
            let existingVirtualDisplayIDs = await self.adbService.fetchScrcpyVirtualDisplayIDs(serial: serial)

            do {
                let launchedNew = try self.launcher.launchApp(
                    device: dev,
                    app: app,
                    settings: self.settings,
                    landscape: effectiveLandscape,
                    forceRestart: forceRestart,
                    replaceRunning: replaceRunning,
                    noPowerOn: !locked,
                    iconPngURL: existingIconURL
                ) { [weak self] pkg, shouldDestroyOnPhone in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.syncRunningState(exitedPackage: pkg, allowAutoSleep: shouldDestroyOnPhone)
                        if shouldDestroyOnPhone && self.settings.shouldForceStopOnClose {
                            await self.adbService.forceStopApp(serial: serial, packageName: pkg)
                        }
                    }
                }
                if launchedNew {
                    self.runningPackages.insert(app.packageName)
                    self.runningCount = self.launcher.runningCount()
                    self.refreshCacheStats()
                    self.enablePhoneAutoRotationForActiveSession(serial: serial)
                    self.scheduleVirtualDisplayOrientationPolicy(
                        serial: serial,
                        packageName: app.packageName,
                        existingDisplayIDs: existingVirtualDisplayIDs,
                        forceLandscape: effectiveLandscape
                    )
                    if locked {
                        self.showTransientStatus("请先解锁手机（锁屏下禁用剪贴板），解锁后自动关屏")
                    }
                    await self.applyAutoScreenOffPolicy(serial: serial, delayNs: 800_000_000, announceUnlockHint: false, knownLocked: locked)
                } else if locked {
                    self.showTransientStatus("请先解锁手机（锁屏状态下 Android 禁用剪贴板）")
                    await self.applyAutoScreenOffPolicy(serial: serial, delayNs: 800_000_000, announceUnlockHint: false, knownLocked: locked)
                } else {
                    await self.applyAutoScreenOffPolicy(serial: serial, delayNs: 300_000_000, announceUnlockHint: false, knownLocked: false)
                }
            } catch {
                self.showTransientStatus("启动失败：\(error.localizedDescription)")
            }
        }
    }

    private func scheduleVirtualDisplayOrientationPolicy(
        serial: String,
        packageName: String,
        existingDisplayIDs: Set<Int>,
        forceLandscape: Bool
    ) {
        Task { [weak self] in
            guard let self else { return }
            for _ in 0..<16 { // up to ~4s while scrcpy creates the virtual display
                try? await Task.sleep(nanoseconds: 250_000_000)
                if Task.isCancelled { return }
                guard self.device?.serial == serial, self.launcher.isRunning(packageName) else { return }
                let currentIDs = await self.adbService.fetchScrcpyVirtualDisplayIDs(serial: serial)
                let newIDs = currentIDs.subtracting(existingDisplayIDs)
                if !newIDs.isEmpty {
                    let sortedNewIDs = newIDs.sorted()
                    if let firstID = sortedNewIDs.first {
                        self.packageVirtualDisplayIDs[packageName] = firstID
                    }
                    for displayID in sortedNewIDs {
                        if forceLandscape {
                            await self.adbService.lockVirtualDisplayLandscape(serial: serial, displayID: displayID)
                        } else {
                            await self.adbService.enableAutoRotationOnVirtualDisplay(serial: serial, displayID: displayID)
                        }
                    }
                    return
                }
            }
        }
    }

    public func launchFullDeX() {
        guard let dev = device else {
            showTransientStatus("未检测到已连接的手机")
            return
        }
        let serial = dev.serial
        Task { [weak self] in
            guard let self else { return }
            if !self.isSystemAwake {
                await self.adbService.wakeScreen(serial: serial)
                self.isSystemAwake = true
                self.device?.isScreenOn = true
                self.syncClipboardState()
                try? await Task.sleep(nanoseconds: 300_000_000)
            }

            // If locked, turn physical screen ON so user can unlock first
            let locked = await self.adbService.isDeviceLocked(serial: serial)
            if locked {
                await self.ensurePhysicalScreen(serial: serial, on: true)
            }

            do {
                let launchedNew = try self.launcher.launchFullDeX(device: dev, settings: self.settings, noPowerOn: !locked) { [weak self] exitCode, errSummary in
                    Task { @MainActor [weak self] in
                        self?.syncRunningState(exitedPackage: ScrcpyLauncher.dexSessionKey, allowAutoSleep: true)
                        if exitCode != 0, let errSummary, !errSummary.isEmpty {
                            self?.showTransientStatus("DeX 启动失败：\(errSummary)")
                        }
                    }
                }
                if launchedNew {
                    self.runningCount = self.launcher.runningCount()
                    self.enablePhoneAutoRotationForActiveSession(serial: serial)
                    if locked {
                        self.showTransientStatus("请先解锁手机，解锁后将自动关屏")
                    } else {
                        self.showTransientStatus("正在启动完整 DeX 桌面...")
                    }
                    await self.applyAutoScreenOffPolicy(serial: serial, delayNs: 1_000_000_000, announceUnlockHint: false, knownLocked: locked)
                } else if locked {
                    self.showTransientStatus("请先解锁手机，解锁后将自动关屏")
                    await self.applyAutoScreenOffPolicy(serial: serial, delayNs: 800_000_000, announceUnlockHint: false, knownLocked: true)
                } else {
                    await self.applyAutoScreenOffPolicy(serial: serial, delayNs: 300_000_000, announceUnlockHint: false, knownLocked: false)
                }
            } catch {
                self.showTransientStatus("启动 DeX 失败：\(error.localizedDescription)")
            }
        }
    }

    public func launchMirror() {
        guard let dev = device else {
            showTransientStatus("未检测到已连接的手机")
            return
        }
        let serial = dev.serial
        // Mirror mode always keeps the physical screen ON and awake
        unlockWatchTask?.cancel()
        unlockWatchTask = nil

        Task { [weak self] in
            guard let self else { return }
            if !self.isSystemAwake {
                await self.adbService.wakeScreen(serial: serial)
                self.isSystemAwake = true
                self.syncClipboardState()
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            await self.ensurePhysicalScreen(serial: serial, on: true)

            do {
                let launchedNew = try self.launcher.launchMirror(device: dev, settings: self.settings) { [weak self] exitCode, errSummary in
                    Task { @MainActor [weak self] in
                        self?.syncRunningState(exitedPackage: ScrcpyLauncher.mirrorSessionKey, allowAutoSleep: true)
                        if exitCode != 0, let errSummary, !errSummary.isEmpty {
                            self?.showTransientStatus("Mirror 启动失败：\(errSummary)")
                        }
                    }
                }
                if launchedNew {
                    self.runningCount = self.launcher.runningCount()
                    self.enablePhoneAutoRotationForActiveSession(serial: serial)
                    self.showTransientStatus("正在启动手机镜像...")
                }
            } catch {
                self.showTransientStatus("启动镜像失败：\(error.localizedDescription)")
            }
        }
    }

    private func ensurePhysicalScreen(serial: String, on: Bool) async {
        var lastError: Error?
        for attempt in 0..<2 {
            do {
                try await displayPowerService.setDisplayPower(serial: serial, on: on)
                if device?.serial == serial {
                    device?.isScreenOn = on
                }
                return
            } catch {
                lastError = error
                if attempt == 0 {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
        }
        if let lastError, !isShuttingDown {
            let action = on ? "亮屏" : "关屏"
            showTransientStatus("自动\(action)失败：\(lastError.localizedDescription)")
        }
    }

    /// For DeX and single-app sessions: keep phone awake (not asleep) and turn OFF the physical screen
    /// once unlocked (unless Mirror mode is active, which always keeps the physical screen ON).
    private func applyAutoScreenOffPolicy(
        serial: String,
        delayNs: UInt64,
        announceUnlockHint: Bool,
        knownLocked: Bool? = nil
    ) async {
        guard !launcher.isRunning(ScrcpyLauncher.mirrorSessionKey) else { return }
        guard launcher.runningCount() > 0 else { return }

        let locked: Bool
        if let knownLocked {
            locked = knownLocked
        } else {
            locked = await adbService.isDeviceLocked(serial: serial)
        }
        if !locked {
            try? await Task.sleep(nanoseconds: delayNs)
            guard !launcher.isRunning(ScrcpyLauncher.mirrorSessionKey),
                  launcher.runningCount() > 0,
                  device?.serial == serial else { return }
            await ensurePhysicalScreen(serial: serial, on: false)
            return
        }

        // Phone is locked: ensure physical screen stays ON for unlocking, then watch for unlock
        await ensurePhysicalScreen(serial: serial, on: true)
        if announceUnlockHint {
            showTransientStatus("请先解锁手机，解锁后将自动关屏")
        }
        startUnlockWatcher(serial: serial)
    }

    private func startUnlockWatcher(serial: String) {
        unlockWatchTask?.cancel()
        unlockWatchTask = Task { [weak self] in
            guard let self else { return }
            for _ in 0..<40 { // poll up to ~60s
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if Task.isCancelled { return }
                guard self.device?.serial == serial,
                      self.launcher.runningCount() > 0,
                      !self.launcher.isRunning(ScrcpyLauncher.mirrorSessionKey) else {
                    return
                }
                let stillLocked = await self.adbService.isDeviceLocked(serial: serial)
                if !stillLocked {
                    self.clipboardSyncService.resyncMacClipboardAfterUnlock()
                    guard self.launcher.runningCount() > 0,
                          !self.launcher.isRunning(ScrcpyLauncher.mirrorSessionKey) else {
                        return
                    }
                    await self.ensurePhysicalScreen(serial: serial, on: false)
                    return
                }
            }
        }
    }

    public func stopApp(_ packageName: String) {
        launcher.stopApp(packageName)
        syncRunningState(exitedPackage: packageName, allowAutoSleep: false)
    }

    public func stopAllApps() {
        unlockWatchTask?.cancel()
        unlockWatchTask = nil
        launcher.stopAll()
        runningPackages.removeAll()
        packageVirtualDisplayIDs.removeAll()
        runningCount = 0
        if let serial = device?.serial, !isShuttingDown {
            Task { [weak self] in
                await self?.handleAllSessionsClosed(serial: serial, allowAutoSleep: true)
            }
        }
    }

    public func shutdown() async {
        isShuttingDown = true
        let nc = NSWorkspace.shared.notificationCenter
        if let wakeObserver {
            nc.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        if let sleepObserver {
            nc.removeObserver(sleepObserver)
            self.sleepObserver = nil
        }
        if let screenSleepObserver {
            nc.removeObserver(screenSleepObserver)
            self.screenSleepObserver = nil
        }
        if let screenWakeObserver {
            nc.removeObserver(screenWakeObserver)
            self.screenWakeObserver = nil
        }
        if let appActivateObserver {
            nc.removeObserver(appActivateObserver)
            self.appActivateObserver = nil
        }
        restoreSavedInputSourceIfNeeded()
        pollTask?.cancel()
        fastPollTask?.cancel()
        unlockWatchTask?.cancel()
        clipboardSyncService.stop()
        await smsMonitorService.stop()
        stopAllApps()
        await restorePhoneRotationIfNeeded(forceForShutdown: true)
        if let serial = device?.serial {
            if !isSystemAwake {
                await adbService.wakeScreen(serial: serial)
            }
            try? await displayPowerService.setDisplayPower(serial: serial, on: true)
        }
        await fileTransferStore.cancelAllAndCleanupForTermination()
        await stopUsbTethering(silent: true)
        await smsMonitorService.updateState(serial: nil, enabled: false) { _ in }
        await displayPowerService.disconnect()
    }

    // MARK: - Pinning & Icons

    public func isPinned(_ packageName: String) -> Bool {
        pinnedPackages.contains(packageName)
    }

    public func togglePin(_ packageName: String) {
        if let idx = pinnedPackages.firstIndex(of: packageName) {
            pinnedPackages.remove(at: idx)
            persistGuiState()
        } else {
            if pinnedPackages.count >= maxPinnedCount {
                showTransientStatus("常用 App 最多保留 \(maxPinnedCount) 个")
                return
            }
            pinnedPackages.append(packageName)
            persistGuiState()
            if let dev = device {
                Task { await extractSingleIcon(serial: dev.serial, packageName: packageName, transport: dev.transport) }
            }
        }
    }

    public func requestIconIfNeeded(for packageName: String) {
        guard let dev = device else { return }
        let needsLabel = appNeedsExtractedLabel(packageName)
        guard icons[packageName] == nil || needsLabel else { return }
        Task {
            await extractSingleIcon(serial: dev.serial, packageName: packageName, transport: dev.transport)
        }
    }

    private func appNeedsExtractedLabel(_ packageName: String) -> Bool {
        guard let app = apps.first(where: { $0.packageName == packageName }) else { return false }
        return app.englishName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (app.customName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    private func syncRunningState(exitedPackage: String, allowAutoSleep: Bool = true) {
        let previousCount = runningCount
        if !launcher.isRunning(exitedPackage) {
            runningPackages.remove(exitedPackage)
            packageVirtualDisplayIDs.removeValue(forKey: exitedPackage)
        }
        runningCount = launcher.runningCount()

        if !isShuttingDown && previousCount > 0 && runningCount == 0 {
            unlockWatchTask?.cancel()
            unlockWatchTask = nil
            if let serial = device?.serial {
                Task { [weak self] in
                    await self?.handleAllSessionsClosed(serial: serial, allowAutoSleep: allowAutoSleep)
                }
            }
        }
    }

    private func enablePhoneAutoRotationForActiveSession(serial: String) {
        let previousTask = rotationOperationTask
        rotationOperationTask = Task { @MainActor [weak self] in
            await previousTask?.value
            guard let self,
                  !self.isShuttingDown,
                  self.device?.serial == serial,
                  self.runningCount > 0 else {
                return
            }
            if self.savedPhoneRotation?.serial != serial {
                let current = await self.adbService.fetchPhoneRotationState(serial: serial)
                guard !self.isShuttingDown,
                      self.device?.serial == serial,
                      self.runningCount > 0 else {
                    return
                }
                if current.hasAnyValue {
                    self.savedPhoneRotation = SavedPhoneRotation(serial: serial, state: current)
                    if current.accelerometerRotation != 1 {
                        await self.adbService.setPhoneAutoRotation(serial: serial, enabled: true)
                    }
                }
            }
        }
    }

    private func restorePhoneRotationIfNeeded(serial: String? = nil, forceForShutdown: Bool = false) async {
        let previousTask = rotationOperationTask
        let task = Task { @MainActor [weak self] in
            await previousTask?.value
            guard let self else { return }
            guard forceForShutdown || self.runningCount == 0 else { return }
            guard let saved = self.savedPhoneRotation else { return }
            if let serial, saved.serial != serial { return }
            self.savedPhoneRotation = nil
            await self.adbService.restorePhoneRotationState(serial: saved.serial, state: saved.state)
        }
        rotationOperationTask = task
        await task.value
    }

    private func handleAllSessionsClosed(serial: String, allowAutoSleep: Bool) async {
        await restorePhoneRotationIfNeeded(serial: serial)
        guard allowAutoSleep else { return }
        await sleepDeviceAfterAllSessionsClosed(serial: serial)
    }

    private func sleepDeviceAfterAllSessionsClosed(serial: String) async {
        guard runningCount == 0, device?.serial == serial else { return }
        isSystemAwake = false
        device?.isScreenOn = false
        await adbService.sleepScreen(serial: serial)
        syncClipboardState()
    }

    private func persistGuiState() {
        configBridge.saveGuiState(GuiState(
            pinnedPackages: pinnedPackages,
            customNames: customNames,
            settings: settings
        ))
    }

    private func preloadCachedIcons() async {
        let allPkgs = Set(pinnedPackages + apps.map(\.packageName))
        for pkg in allPkgs {
            if icons[pkg] != nil { continue }
            let path = await iconExtractor.cachedIconPath(for: pkg)
            if FileManager.default.fileExists(atPath: path.path),
               let img = NSImage(contentsOf: path) {
                icons[pkg] = img
            }
        }
    }

    private func scheduleIconExtraction(for dev: PhoneDevice) {
        // Avoid pulling full base.apk files (often 100-300 MB each) over Wi-Fi radio;
        // cached icons from previous USB sessions are already loaded by preloadCachedIcons().
        guard dev.transport == .usb else { return }

        let pinned = pinnedPackages
        let missingLabels = apps
            .filter { $0.englishName.isEmpty && ($0.customName?.isEmpty ?? true) }
            .map(\.packageName)
        let visibleApps = apps.prefix(20).map(\.packageName)

        Task.detached(priority: .utility) { [weak self] in
            var queued = Set<String>()
            for pkg in pinned + missingLabels + visibleApps {
                guard queued.insert(pkg).inserted else { continue }
                await self?.extractSingleIcon(serial: dev.serial, packageName: pkg, transport: dev.transport)
            }
            await self?.refreshCacheStats()
        }
    }

    private func extractSingleIcon(serial: String, packageName: String, transport: DeviceTransport) async {
        let needsLabel = appNeedsExtractedLabel(packageName)
        if icons[packageName] != nil && !needsLabel { return }
        let result = await iconExtractor.extractIconAndLabelIfNeeded(
            serial: serial,
            packageName: packageName,
            transport: transport,
            needLabel: needsLabel
        )
        if let url = result.iconURL, icons[packageName] == nil, let img = NSImage(contentsOf: url) {
            icons[packageName] = img
        }
        if let label = result.label, !label.isEmpty,
           let idx = apps.firstIndex(where: { $0.packageName == packageName }),
           apps[idx].englishName.isEmpty {
            let old = apps[idx]
            apps[idx] = PhoneApp(
                packageName: old.packageName,
                englishName: label,
                customName: old.customName,
                isSystem: old.isSystem
            )
            apps.sort { lhs, rhs in
                lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
            }
        }
    }

    private func showTransientStatus(_ message: String) {
        statusMessage = message
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if self?.statusMessage == message {
                self?.statusMessage = nil
            }
        }
    }
}
