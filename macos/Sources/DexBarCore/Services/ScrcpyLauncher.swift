import AppKit
import CoreGraphics
import Foundation

public struct RunningAppSession: Equatable, Sendable {
    public let pid: Int32
    public let app: PhoneApp
    public let isLandscape: Bool

    public init(pid: Int32, app: PhoneApp, isLandscape: Bool) {
        self.pid = pid
        self.app = app
        self.isLandscape = isLandscape
    }
}

public final class ScrcpyLauncher {
    public static let dexSessionKey = "__dex_full_session__"
    public static let mirrorSessionKey = "__dex_mirror_session__"

    public let tools: DexToolPaths
    private let lock = NSLock()
    private var runningProcesses: [String: [Process]] = [:]
    private var processSessions: [ObjectIdentifier: RunningAppSession] = [:]
    private var suppressedForceStopIDs: Set<ObjectIdentifier> = []

    public init(tools: DexToolPaths) {
        self.tools = tools
    }

    public static func buildAppArguments(
        serial: String,
        app: PhoneApp,
        settings: AppSettings,
        landscape: Bool,
        forceRestart: Bool? = nil,
        transport: DeviceTransport,
        suppressAudio: Bool = false,
        noPowerOn: Bool = false
    ) -> [String] {
        let shouldRestart = forceRestart ?? settings.restartOnLaunch
        let startTarget = shouldRestart ? "+\(app.packageName)" : app.packageName

        let newDisplayArg: String
        if landscape {
            newDisplayArg = "--new-display=\(settings.landscapeResolution.rawValue)"
        } else if let dpi = settings.dpi, dpi > 0 {
            newDisplayArg = "--new-display=/\(dpi)"
        } else {
            newDisplayArg = "--new-display"
        }

        let bitrate = settings.effectiveBitrateMbps(for: transport)
        let fps = max(15, settings.maxFps)

        var args: [String] = [
            "-s", serial,
            newDisplayArg,
            "--no-vd-system-decorations",
            "--start-app=\(startTarget)"
        ]
        if !landscape, let maxSize = settings.effectiveMaxSize {
            args.append("--max-size=\(maxSize)")
        }
        if settings.keepAppOnClose {
            args.append("--no-vd-destroy-content")
        }
        args += [
            "--keyboard=uhid",
            "--mouse=sdk",
            "--display-ime-policy=local",
            "--window-title=\(app.displayName) (dex app)",
            "--shortcut-mod=lsuper,rsuper",
            "--keep-active",
            "--disable-screensaver",
            "--max-fps=\(fps)",
            "--video-bit-rate=\(bitrate)M",
            "--no-clipboard-autosync"
        ]
        if noPowerOn {
            args.append("--no-power-on")
        }
        if settings.stayAwake && transport == .usb {
            args.append("--stay-awake")
        }
        if transport == .wifi {
            args.append("--video-buffer=50")
        }
        if settings.muteAudio || suppressAudio {
            args.append("--no-audio")
        } else if let audioBitrate = settings.effectiveAudioBitrate {
            args.append("--audio-bit-rate=\(audioBitrate)")
        }
        return args
    }

    public static func buildDeXArguments(
        serial: String,
        settings: AppSettings,
        transport: DeviceTransport,
        suppressAudio: Bool = false,
        noPowerOn: Bool = false
    ) -> [String] {
        let bitrate = settings.effectiveBitrateMbps(for: transport)
        let fps = max(15, settings.maxFps)
        var args = [
            "-s", serial,
            "--new-display=\(settings.dexResolution.rawValue)",
            "--flex-display",
            "--keyboard=uhid",
            "--mouse=uhid",
            "--mouse-bind=++++:bhsn",
            "--display-ime-policy=local",
            "--window-title=Galaxy DeX",
            "--shortcut-mod=lsuper,rsuper",
            "--keep-active",
            "--disable-screensaver",
            "--max-fps=\(fps)",
            "--video-bit-rate=\(bitrate)M",
            "--no-clipboard-autosync"
        ]
        if noPowerOn {
            args.append("--no-power-on")
        }
        if settings.keepAppOnClose {
            args.append("--no-vd-destroy-content")
        }
        if settings.stayAwake && transport == .usb {
            args.append("--stay-awake")
        }
        if transport == .wifi {
            args.append("--video-buffer=50")
        }
        if settings.muteAudio || suppressAudio {
            args.append("--no-audio")
        } else if let audioBitrate = settings.effectiveAudioBitrate {
            args.append("--audio-bit-rate=\(audioBitrate)")
        }
        return args
    }

    public static func buildMirrorArguments(
        serial: String,
        deviceName: String,
        settings: AppSettings,
        transport: DeviceTransport,
        suppressAudio: Bool = false
    ) -> [String] {
        let bitrate = settings.effectiveBitrateMbps(for: transport)
        let fps = max(15, settings.maxFps)
        var args = [
            "-s", serial,
            "--keyboard=uhid",
            "--window-title=\(deviceName) (Mirror)",
            "--shortcut-mod=lsuper,rsuper",
            "--keep-active",
            "--disable-screensaver",
            "--max-fps=\(fps)",
            "--video-bit-rate=\(bitrate)M",
            "--no-clipboard-autosync"
        ]
        if let maxSize = settings.effectiveMaxSize {
            args.append("--max-size=\(maxSize)")
        }
        if settings.stayAwake && transport == .usb {
            args.append("--stay-awake")
        }
        if transport == .wifi {
            args.append("--video-buffer=50")
        }
        if settings.muteAudio || suppressAudio {
            args.append("--no-audio")
        } else if let audioBitrate = settings.effectiveAudioBitrate {
            args.append("--audio-bit-rate=\(audioBitrate)")
        }
        return args
    }

    public static func buildDexScriptArguments(
        dexPath: String,
        settings: AppSettings,
        transport: DeviceTransport,
        suppressAudio: Bool = false,
        noPowerOn: Bool = false
    ) -> [String] {
        let bitrate = settings.effectiveBitrateMbps(for: transport)
        let fps = max(15, settings.maxFps)
        var args = [
            "bash",
            dexPath,
            "code",
            "--res", settings.dexResolution.sizePart,
            "--dpi", settings.dexResolution.dpiPart
        ]
        if transport == .usb {
            args.append("--usb")
        } else {
            args.append("--wifi")
        }
        // Pass IME policy, FPS, bitrate, shortcut modifiers, clipboard sync, and audio via `--` so both older and newer `dex` scripts work seamlessly.
        args += [
            "--",
            "--shortcut-mod=lsuper,rsuper",
            "--display-ime-policy=local",
            "--max-fps=\(fps)",
            "--video-bit-rate=\(bitrate)M",
            "--no-clipboard-autosync"
        ]
        if noPowerOn {
            args.append("--no-power-on")
        }
        if settings.muteAudio || suppressAudio {
            args.append("--no-audio")
        } else if let audioBitrate = settings.effectiveAudioBitrate {
            args.append("--audio-bit-rate=\(audioBitrate)")
        }
        return args
    }

    /// Pure helper for unit tests: checks whether `windowList` contains a normal-layer on-screen window owned by `pid`.
    public static func hasOnScreenWindow(pid: Int32, inWindowList windowList: [[String: Any]]) -> Bool {
        for info in windowList {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? Int32,
                  ownerPID == pid else { continue }
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            if layer == 0 {
                return true
            }
        }
        return false
    }

    /// Returns the CoreGraphics bounds (top-left origin) of the largest normal-layer window owned by `pid`.
    public static func primaryWindowBounds(forPID pid: Int32, inWindowList windowList: [[String: Any]]) -> CGRect? {
        var bestRect: CGRect?
        var bestArea: CGFloat = 0
        for info in windowList {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? Int32,
                  ownerPID == pid else { continue }
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            guard layer == 0 else { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.width >= 80, rect.height >= 80 else {
                continue
            }
            let area = rect.width * rect.height
            if area > bestArea {
                bestArea = area
                bestRect = rect
            }
        }
        return bestRect
    }

    public static func primaryWindowBounds(forPID pid: Int32) -> CGRect? {
        primaryWindowBounds(forPID: pid, inWindowList: currentOnScreenWindowList())
    }

    private static func currentOnScreenWindowList() -> [[String: Any]] {
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    }

    private static func currentScrcpyPIDs() -> Set<Int32> {
        let apps = NSWorkspace.shared.runningApplications
        var result: Set<Int32> = []
        for app in apps {
            if app.executableURL?.lastPathComponent.lowercased() == "scrcpy"
                || app.localizedName?.lowercased() == "scrcpy" {
                result.insert(app.processIdentifier)
            }
        }
        return result
    }

    private static func activateApplication(_ app: NSRunningApplication) {
        let work = {
            if let currentApp = NSApp {
                currentApp.yieldActivation(to: app)
            }
            app.unhide()
            app.activate(options: [.activateAllWindows])
        }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    private static func bringProcessToFrontWhenReady(_ process: Process) {
        let pid = process.processIdentifier
        guard pid > 0 else { return }
        Task.detached(priority: .userInitiated) {
            for _ in 0..<35 { // up to ~5.25s
                if !process.isRunning { return }
                let windows = Self.currentOnScreenWindowList()
                if Self.hasOnScreenWindow(pid: pid, inWindowList: windows),
                   let app = NSRunningApplication(processIdentifier: pid) {
                    Self.activateApplication(app)
                    return
                }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            if process.isRunning, let app = NSRunningApplication(processIdentifier: pid) {
                Self.activateApplication(app)
            }
        }
    }

    private static func bringNewScrcpyWindowToFront(process: Process, existingPIDs: Set<Int32>) {
        Task.detached(priority: .userInitiated) {
            for _ in 0..<45 { // up to ~6.75s (dex script may negotiate overlay/server first)
                if !process.isRunning { return }
                let windows = Self.currentOnScreenWindowList()
                let newPIDs = Self.currentScrcpyPIDs().subtracting(existingPIDs)
                for pid in newPIDs {
                    if Self.hasOnScreenWindow(pid: pid, inWindowList: windows),
                       let app = NSRunningApplication(processIdentifier: pid) {
                        Self.activateApplication(app)
                        return
                    }
                }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
    }

    /// Activates an existing running window for `packageName` if one exists.
    /// Returns `true` if a running process was found and activated.
    @discardableResult
    public func activateRunningApp(_ packageName: String) -> Bool {
        lock.lock()
        let procs = (runningProcesses[packageName] ?? []).filter { $0.isRunning }
        lock.unlock()
        guard let target = procs.last else { return false }

        let pid = target.processIdentifier
        if let app = NSRunningApplication(processIdentifier: pid) {
            Self.activateApplication(app)
            return true
        }
        return false
    }

    /// Launches a single app window. Returns `true` if a new process was started, `false` if an existing window was brought to front.
    /// `onExit` receives `(packageName, shouldDestroyOnPhone)` where `shouldDestroyOnPhone` is `true` only when no instances remain
    /// and the exit was not caused by an explicit force-restart or orientation-switch replacement.
    public func launchApp(
        device: PhoneDevice,
        app: PhoneApp,
        settings: AppSettings,
        landscape: Bool = false,
        forceRestart: Bool? = nil,
        replaceRunning: Bool = false,
        noPowerOn: Bool = false,
        iconPngURL: URL? = nil,
        onExit: @escaping @Sendable (_ packageName: String, _ shouldDestroyOnPhone: Bool) -> Void
    ) throws -> Bool {
        if settings.singleInstance && !replaceRunning && forceRestart != true && activateRunningApp(app.packageName) {
            return false
        }
        if replaceRunning || forceRestart == true {
            detachAndTerminateApp(app.packageName)
        }

        // Only the first active mirrored window forwards audio to avoid spawning duplicate
        // Android AudioRecord + Opus pipelines when multiple windows are open.
        let suppressAudio = runningCount() > 0
        let args = Self.buildAppArguments(
            serial: device.serial,
            app: app,
            settings: settings,
            landscape: landscape,
            forceRestart: forceRestart,
            transport: device.transport,
            suppressAudio: suppressAudio,
            noPowerOn: noPowerOn
        )

        let process = Process()
        var env = ProcessInfo.processInfo.environment
        env["ADB"] = tools.adbPath

        // Only use the copied `.app` wrapper when `scrcpyServerPath` is known so scrcpy always finds scrcpy-server.
        // Also pass `SCRCPY_ICON_DIR` so SDL3's `SDL_SetWindowIcon` uses our badged app icon instead of overwriting
        // the Dock icon with scrcpy's default Android robot icon once the window opens.
        if settings.dockAppIcon,
           let serverPath = tools.scrcpyServerPath,
           let wrapper = AppWrapperBuilder.prepareWrapper(
               packageName: app.packageName,
               displayName: app.displayName,
               iconPngURL: iconPngURL,
               scrcpyPath: tools.scrcpyPath,
               wrapperCacheDir: tools.wrapperCacheDir
           ) {
            process.executableURL = wrapper.executableURL
            env["SCRCPY_SERVER_PATH"] = serverPath
            if let iconDir = wrapper.iconDirURL {
                env["SCRCPY_ICON_DIR"] = iconDir.path
            } else {
                env.removeValue(forKey: "SCRCPY_ICON_DIR")
            }
        } else {
            process.executableURL = URL(fileURLWithPath: tools.scrcpyPath)
            env.removeValue(forKey: "SCRCPY_SERVER_PATH")
            env.removeValue(forKey: "SCRCPY_ICON_DIR")
        }

        process.arguments = args
        process.environment = env

        let nullOut = FileHandle.nullDevice
        process.standardOutput = nullOut
        process.standardError = nullOut

        let pkg = app.packageName
        process.terminationHandler = { [weak self] proc in
            let shouldDestroy = self?.removeProcess(proc, for: pkg) ?? false
            onExit(pkg, shouldDestroy)
        }

        try process.run()
        let session = RunningAppSession(
            pid: process.processIdentifier,
            app: app,
            isLandscape: landscape
        )
        addProcess(process, for: pkg, session: session)
        Self.bringProcessToFrontWhenReady(process)
        return true
    }

    @discardableResult
    public func launchFullDeX(
        device: PhoneDevice,
        settings: AppSettings,
        noPowerOn: Bool = false,
        onExit: (@Sendable (_ exitCode: Int32, _ errorSummary: String?) -> Void)? = nil
    ) throws -> Bool {
        if settings.singleInstance && activateRunningApp(Self.dexSessionKey) {
            return false
        }

        let suppressAudio = runningCount() > 0
        let process = Process()
        var env = ProcessInfo.processInfo.environment
        env["ADB"] = tools.adbPath
        env["DEX_ADB"] = tools.adbPath
        env["DEX_SCRCPY"] = tools.scrcpyPath
        env["DEX_NO_TUI"] = "1"
        let currentPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        if !currentPath.contains("/opt/homebrew/bin") {
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(currentPath)"
        }

        if let dexPath = tools.dexScriptPath {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = Self.buildDexScriptArguments(
                dexPath: dexPath,
                settings: settings,
                transport: device.transport,
                suppressAudio: suppressAudio,
                noPowerOn: noPowerOn
            )
        } else {
            process.executableURL = URL(fileURLWithPath: tools.scrcpyPath)
            process.arguments = Self.buildDeXArguments(
                serial: device.serial,
                settings: settings,
                transport: device.transport,
                suppressAudio: suppressAudio,
                noPowerOn: noPowerOn
            )
            if let serverPath = tools.scrcpyServerPath {
                env["SCRCPY_SERVER_PATH"] = serverPath
            }
        }

        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        process.standardError = errPipe

        final class ErrBox: @unchecked Sendable {
            private let lock = NSLock()
            var data = Data()
            func append(_ chunk: Data) {
                lock.lock()
                if data.count < 16_384 {
                    data.append(chunk)
                }
                lock.unlock()
            }
            func summary() -> String? {
                lock.lock()
                defer { lock.unlock() }
                guard let text = String(data: data, encoding: .utf8) else { return nil }
                return text
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .last(where: { !$0.isEmpty })
            }
        }
        let errBox = ErrBox()
        let errHandle = errPipe.fileHandleForReading
        errHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                errBox.append(chunk)
            }
        }

        let key = Self.dexSessionKey
        process.terminationHandler = { [weak self] proc in
            errHandle.readabilityHandler = nil
            _ = self?.removeProcess(proc, for: key)
            let code = proc.terminationStatus
            let summary = code == 0 ? nil : errBox.summary()
            onExit?(code, summary)
        }

        let existingScrcpyPIDs = (tools.dexScriptPath != nil) ? Self.currentScrcpyPIDs() : []
        try process.run()
        addProcess(process, for: key)
        if tools.dexScriptPath != nil {
            Self.bringNewScrcpyWindowToFront(process: process, existingPIDs: existingScrcpyPIDs)
        } else {
            Self.bringProcessToFrontWhenReady(process)
        }
        return true
    }

    @discardableResult
    public func launchMirror(
        device: PhoneDevice,
        settings: AppSettings,
        onExit: (@Sendable (_ exitCode: Int32, _ errorSummary: String?) -> Void)? = nil
    ) throws -> Bool {
        if settings.singleInstance && activateRunningApp(Self.mirrorSessionKey) {
            return false
        }

        let process = Process()
        var env = ProcessInfo.processInfo.environment
        env["ADB"] = tools.adbPath
        if let serverPath = tools.scrcpyServerPath {
            env["SCRCPY_SERVER_PATH"] = serverPath
        } else {
            env.removeValue(forKey: "SCRCPY_SERVER_PATH")
        }

        let suppressAudio = runningCount() > 0
        process.executableURL = URL(fileURLWithPath: tools.scrcpyPath)
        process.arguments = Self.buildMirrorArguments(
            serial: device.serial,
            deviceName: device.modelName,
            settings: settings,
            transport: device.transport,
            suppressAudio: suppressAudio
        )
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        process.standardError = errPipe

        final class MirrorErrBox: @unchecked Sendable {
            private let lock = NSLock()
            var data = Data()
            func append(_ chunk: Data) {
                lock.lock()
                if data.count < 16_384 { data.append(chunk) }
                lock.unlock()
            }
            func summary() -> String? {
                lock.lock()
                defer { lock.unlock() }
                guard let text = String(data: data, encoding: .utf8) else { return nil }
                return text
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .last(where: { !$0.isEmpty })
            }
        }
        let errBox = MirrorErrBox()
        let errHandle = errPipe.fileHandleForReading
        errHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                errBox.append(chunk)
            }
        }

        let key = Self.mirrorSessionKey
        process.terminationHandler = { [weak self] proc in
            errHandle.readabilityHandler = nil
            _ = self?.removeProcess(proc, for: key)
            let code = proc.terminationStatus
            let summary = code == 0 ? nil : errBox.summary()
            onExit?(code, summary)
        }

        try process.run()
        addProcess(process, for: key)
        Self.bringProcessToFrontWhenReady(process)
        return true
    }

    public func isRunning(_ packageName: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !(runningProcesses[packageName]?.isEmpty ?? true)
    }

    public func runningCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return runningProcesses.values.reduce(0) { $0 + $1.count }
    }

    /// Returns currently running single-app sessions (excluding full DeX and Mirror).
    public func activeAppSessions() -> [RunningAppSession] {
        lock.lock()
        defer { lock.unlock() }
        var result: [RunningAppSession] = []
        for (pkg, procs) in runningProcesses {
            if pkg == Self.dexSessionKey || pkg == Self.mirrorSessionKey {
                continue
            }
            for proc in procs where proc.isRunning {
                if let session = processSessions[ObjectIdentifier(proc)] {
                    result.append(session)
                }
            }
        }
        return result
    }

    /// Returns the active single-app session matching `app` (by PID or wrapper bundle ID), if any.
    public func activeSession(for app: NSRunningApplication) -> RunningAppSession? {
        let pid = app.processIdentifier
        let sessions = activeAppSessions()
        if let byPID = sessions.first(where: { $0.pid == pid }) {
            return byPID
        }
        if let bundleID = app.bundleIdentifier, bundleID.hasPrefix("com.dexbar.app.") {
            let suffix = String(bundleID.dropFirst("com.dexbar.app.".count))
            if let byBundle = sessions.first(where: {
                $0.app.packageName == suffix
                    || $0.app.packageName.replacingOccurrences(of: "_", with: "-") == suffix
            }) {
                return byBundle
            }
        }
        return nil
    }

    /// Returns `true` if `app` belongs to one of DexBar's mirrored phone windows
    /// (per-app wrapper bundle, direct `scrcpy` window, Mirror, or `bin/dex` child `scrcpy`).
    public func isPhoneWindowApp(_ app: NSRunningApplication) -> Bool {
        if let bundleID = app.bundleIdentifier, bundleID.hasPrefix("com.dexbar.app.") {
            return true
        }
        let pid = app.processIdentifier
        lock.lock()
        let matchesTrackedPID = runningProcesses.values.contains { procs in
            procs.contains { $0.isRunning && $0.processIdentifier == pid }
        }
        let hasActiveSessions = !runningProcesses.isEmpty
        lock.unlock()
        if matchesTrackedPID {
            return true
        }
        if hasActiveSessions {
            if app.executableURL?.lastPathComponent.lowercased() == "scrcpy"
                || app.localizedName?.lowercased() == "scrcpy" {
                return true
            }
        }
        return false
    }

    public func stopApp(_ packageName: String, suppressForceStop: Bool = false) {
        lock.lock()
        let procs = runningProcesses[packageName] ?? []
        if suppressForceStop {
            for proc in procs {
                suppressedForceStopIDs.insert(ObjectIdentifier(proc))
            }
        }
        lock.unlock()
        for proc in procs where proc.isRunning {
            proc.terminate()
        }
    }

    public func stopAll() {
        lock.lock()
        let all = runningProcesses.values.flatMap { $0 }
        lock.unlock()
        for proc in all where proc.isRunning {
            proc.terminate()
        }
    }

    private func detachAndTerminateApp(_ packageName: String) {
        lock.lock()
        let procs = runningProcesses.removeValue(forKey: packageName) ?? []
        for proc in procs {
            let id = ObjectIdentifier(proc)
            suppressedForceStopIDs.insert(id)
            processSessions.removeValue(forKey: id)
        }
        lock.unlock()
        for proc in procs where proc.isRunning {
            proc.terminate()
        }
    }

    private func addProcess(_ proc: Process, for pkg: String, session: RunningAppSession? = nil) {
        lock.lock()
        runningProcesses[pkg, default: []].append(proc)
        if let session {
            processSessions[ObjectIdentifier(proc)] = session
        }
        lock.unlock()
    }

    /// Removes `proc` from tracking and returns `true` iff no instances of `pkg` remain and
    /// this process was not suppressed from triggering `am force-stop`.
    private func removeProcess(_ proc: Process, for pkg: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let id = ObjectIdentifier(proc)
        let suppressed = suppressedForceStopIDs.remove(id) != nil
        processSessions.removeValue(forKey: id)
        runningProcesses[pkg]?.removeAll { $0 === proc }
        let remaining = runningProcesses[pkg]?.count ?? 0
        if remaining == 0 {
            runningProcesses.removeValue(forKey: pkg)
        }
        return !suppressed && remaining == 0
    }
}
