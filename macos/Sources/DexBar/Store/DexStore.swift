import AppKit
import DexBarCore
import Foundation
import Observation

public enum AppFilterMode: String, CaseIterable {
    case user = "用户"
    case all = "全部"
}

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
    public var filterMode: AppFilterMode = .user
    public var settings: AppSettings
    public var isLoadingApps: Bool = false
    public var statusMessage: String?
    public var metrics: DeviceMetrics?
    public var isTogglingScreen: Bool = false

    public let maxPinnedCount = 5

    private let tools: DexToolPaths
    private let configBridge: ConfigBridge
    private let adbService: AdbService
    private let displayPowerService: ScrcpyDisplayPowerService
    private let launcher: ScrcpyLauncher
    private let iconExtractor: ApkIconExtractor
    private var pollTask: Task<Void, Never>?
    private var fastPollTask: Task<Void, Never>?
    private var lastLoadedSerial: String?
    private var lastCpuSample: CpuSample?
    private var isSystemAwake: Bool = true
    private var isPopoverVisible = false

    public init() {
        let tools = DexToolPaths.detect()
        self.tools = tools
        self.configBridge = ConfigBridge(configDir: tools.configDir)
        self.adbService = AdbService(tools: tools)
        self.displayPowerService = ScrcpyDisplayPowerService(tools: tools)
        self.launcher = ScrcpyLauncher(tools: tools)
        self.iconExtractor = ApkIconExtractor(tools: tools)
        self.settings = configBridge.loadSettings()

        let gui = configBridge.loadGuiState()
        self.pinnedPackages = Array(gui.pinnedPackages.prefix(maxPinnedCount))
        self.customNames = gui.customNames

        startPolling()
    }

    public var pinnedApps: [PhoneApp] {
        let map = Dictionary(uniqueKeysWithValues: apps.map { ($0.packageName, $0) })
        return pinnedPackages.compactMap { pkg in
            if let existing = map[pkg] { return existing }
            // Keep pinned placeholder visible even before full list finishes loading
            return PhoneApp(
                packageName: pkg,
                englishName: "",
                customName: customNames[pkg] ?? ConfigBridge.builtInChineseNames[pkg],
                isSystem: false
            )
        }
    }

    public var filteredApps: [PhoneApp] {
        let base: [PhoneApp]
        switch filterMode {
        case .user:
            base = apps.filter { !$0.isSystem }
        case .all:
            base = apps
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        return base.filter { $0.matches(query: q) }
    }

    public func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshDevice(loadAppsIfNeeded: true)
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    public func refreshDevice(loadAppsIfNeeded: Bool = false) async {
        let detected = await adbService.detectDevice()
        self.device = detected

        if let detected {
            if lastLoadedSerial != detected.serial {
                lastCpuSample = nil
                metrics = nil
            }
            if loadAppsIfNeeded && (lastLoadedSerial != detected.serial || apps.isEmpty) {
                await refreshApps(for: detected)
            }
        } else {
            lastLoadedSerial = nil
            lastCpuSample = nil
            metrics = nil
            await displayPowerService.disconnect()
        }
    }

    public func refreshApps(for targetDevice: PhoneDevice? = nil) async {
        guard let dev = targetDevice ?? device else { return }
        guard !isLoadingApps else { return }
        isLoadingApps = true
        defer { isLoadingApps = false }

        let fetched = await adbService.fetchApps(serial: dev.serial, customNames: customNames)
        self.apps = fetched
        self.lastLoadedSerial = dev.serial

        // Seed default pinned apps once if user has none saved yet
        if pinnedPackages.isEmpty {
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
            if seeded.count < 5 {
                let extra = fetched
                    .filter { !$0.isSystem && !seeded.contains($0.packageName) }
                    .prefix(5 - seeded.count)
                    .map(\.packageName)
                seeded.append(contentsOf: extra)
            }
            if !seeded.isEmpty {
                pinnedPackages = Array(seeded.prefix(maxPinnedCount))
                persistGuiState()
            }
        }

        // Load any already-cached icons from disk immediately, then kick off background extraction
        await preloadCachedIcons()
        scheduleIconExtraction(for: dev)
    }

    public func setPopoverVisible(_ visible: Bool) {
        isPopoverVisible = visible
        fastPollTask?.cancel()
        fastPollTask = nil

        guard visible else { return }
        fastPollTask = Task { [weak self] in
            await self?.refreshDevice(loadAppsIfNeeded: true)
            await self?.syncLiveSnapshot()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { break }
                await self?.syncLiveSnapshot()
            }
        }
    }

    public func syncLiveSnapshot() async {
        guard let dev = device else { return }
        let snapshot = await adbService.fetchLiveSnapshot(
            serial: dev.serial,
            previousCpuSample: lastCpuSample
        )
        guard device?.serial == dev.serial else { return }
        lastCpuSample = snapshot.cpuSample
        isSystemAwake = snapshot.isSystemAwake
        if !isTogglingScreen && device?.isScreenOn != snapshot.isScreenOn {
            device?.isScreenOn = snapshot.isScreenOn
        }
        if let battery = snapshot.batteryLevel, device?.batteryLevel != battery {
            device?.batteryLevel = battery
        }
        if snapshot.metrics.hasAnyValue {
            // Preserve previous CPU reading on the very first /proc/stat sample if unavailable
            let cpu = snapshot.metrics.cpuPercent ?? metrics?.cpuPercent
            metrics = DeviceMetrics(
                cpuPercent: cpu,
                memoryUsedMB: snapshot.metrics.memoryUsedMB,
                memoryTotalMB: snapshot.metrics.memoryTotalMB,
                memoryPercent: snapshot.metrics.memoryPercent,
                temperatureCelsius: snapshot.metrics.temperatureCelsius
            )
        }
    }

    public func setCJK(_ enabled: Bool) {
        guard settings.cjkEnabled != enabled else { return }
        settings.cjkEnabled = enabled
        configBridge.saveCJK(enabled)
    }

    public func toggleScreenPower() {
        guard let dev = device else { return }
        setScreenOn(!dev.isScreenOn)
    }

    public func setScreenOn(_ on: Bool) {
        guard let dev = device, !isTogglingScreen else { return }
        let previousState = dev.isScreenOn
        isTogglingScreen = true
        device?.isScreenOn = on

        Task { [weak self] in
            guard let self else { return }
            defer { self.isTogglingScreen = false }
            do {
                if on && !self.isSystemAwake {
                    await self.adbService.wakeScreen(serial: dev.serial)
                    self.isSystemAwake = true
                }
                try await self.displayPowerService.setDisplayPower(serial: dev.serial, on: on)
            } catch {
                self.device?.isScreenOn = previousState
                self.showTransientStatus(error.localizedDescription)
                return
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
            await self.syncLiveSnapshot()
        }
    }

    public func launchApp(_ app: PhoneApp, landscape: Bool = false, forceRestart: Bool? = nil) {
        guard let dev = device else {
            showTransientStatus("未检测到已连接的手机")
            return
        }

        // Only wake if Android system itself is asleep; keep physical screen off if user turned it off via Cmd+O / 关屏
        Task { [weak self] in
            guard let self else { return }
            if !self.isSystemAwake {
                await self.adbService.wakeScreen(serial: dev.serial)
                self.isSystemAwake = true
            }
            do {
                try self.launcher.launchApp(
                    device: dev,
                    app: app,
                    settings: self.settings,
                    landscape: landscape,
                    forceRestart: forceRestart
                ) { [weak self] pkg in
                    Task { @MainActor [weak self] in
                        self?.syncRunningState(exitedPackage: pkg)
                    }
                }
                self.runningPackages.insert(app.packageName)
                self.runningCount = self.launcher.runningCount()
            } catch {
                self.showTransientStatus("启动失败：\(error.localizedDescription)")
            }
        }
    }

    public func launchFullDeX() {
        guard let dev = device else {
            showTransientStatus("未检测到已连接的手机")
            return
        }
        do {
            try launcher.launchFullDeX(device: dev, cjkEnabled: settings.cjkEnabled)
            showTransientStatus("正在启动完整 DeX 桌面...")
        } catch {
            showTransientStatus("启动 DeX 失败：\(error.localizedDescription)")
        }
    }

    public func stopApp(_ packageName: String) {
        launcher.stopApp(packageName)
        syncRunningState(exitedPackage: packageName)
    }

    public func stopAllApps() {
        launcher.stopAll()
        runningPackages.removeAll()
        runningCount = 0
    }

    public func shutdown() async {
        pollTask?.cancel()
        fastPollTask?.cancel()
        stopAllApps()
        await displayPowerService.disconnect()
    }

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
        guard icons[packageName] == nil, let dev = device else { return }
        Task {
            await extractSingleIcon(serial: dev.serial, packageName: packageName, transport: dev.transport)
        }
    }

    private func syncRunningState(exitedPackage: String) {
        if !launcher.isRunning(exitedPackage) {
            runningPackages.remove(exitedPackage)
        }
        runningCount = launcher.runningCount()
    }

    private func persistGuiState() {
        configBridge.saveGuiState(GuiState(
            pinnedPackages: pinnedPackages,
            customNames: customNames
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
        let pinned = pinnedPackages
        let visibleUser = apps.filter { !$0.isSystem }.prefix(15).map(\.packageName)

        Task.detached(priority: .utility) { [weak self] in
            // 1. Always prioritize pinned apps first
            for pkg in pinned {
                await self?.extractSingleIcon(serial: dev.serial, packageName: pkg, transport: dev.transport)
            }
            // 2. Over USB, also warm cache for the first batch of user apps; on Wi-Fi keep bandwidth free
            if dev.transport == .usb {
                for pkg in visibleUser where !pinned.contains(pkg) {
                    await self?.extractSingleIcon(serial: dev.serial, packageName: pkg, transport: dev.transport)
                }
            }
        }
    }

    private func extractSingleIcon(serial: String, packageName: String, transport: DeviceTransport) async {
        if icons[packageName] != nil { return }
        if let url = await iconExtractor.extractIconIfNeeded(
            serial: serial,
            packageName: packageName,
            transport: transport
        ), let img = NSImage(contentsOf: url) {
            icons[packageName] = img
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
