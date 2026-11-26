import Foundation

public final class ScrcpyLauncher {
    public let tools: DexToolPaths
    private let lock = NSLock()
    private var runningProcesses: [String: [Process]] = [:]

    public init(tools: DexToolPaths) {
        self.tools = tools
    }

    public static func buildAppArguments(
        serial: String,
        app: PhoneApp,
        settings: AppSettings,
        landscape: Bool,
        forceRestart: Bool? = nil,
        transport: DeviceTransport
    ) -> [String] {
        let shouldRestart = forceRestart ?? settings.restartOnLaunch
        let startTarget = shouldRestart ? "+\(app.packageName)" : app.packageName

        let newDisplayArg: String
        if landscape {
            newDisplayArg = "--new-display=1920x1080/240"
        } else if let dpi = settings.dpi, dpi > 0 {
            newDisplayArg = "--new-display=/\(dpi)"
        } else {
            newDisplayArg = "--new-display"
        }

        let bitrate = transport == .wifi ? 6 : 12
        let imePolicy = settings.cjkEnabled ? "local" : "hide"

        var args: [String] = [
            "-s", serial,
            newDisplayArg,
            "--no-vd-system-decorations",
            "--start-app=\(startTarget)"
        ]
        if settings.keepAppOnClose {
            args.append("--no-vd-destroy-content")
        }
        args += [
            "--keyboard=uhid",
            "--mouse=sdk",
            "--display-ime-policy=\(imePolicy)",
            "--window-title=\(app.displayName) (dex app)",
            "--shortcut-mod=lsuper",
            "--keep-active",
            "--disable-screensaver",
            "--max-fps=60",
            "--video-bit-rate=\(bitrate)M"
        ]
        if transport == .usb {
            args.append("--stay-awake")
        } else {
            args.append("--video-buffer=50")
        }
        if settings.muteAudio {
            args.append("--no-audio")
        }
        return args
    }

    public func launchApp(
        device: PhoneDevice,
        app: PhoneApp,
        settings: AppSettings,
        landscape: Bool = false,
        forceRestart: Bool? = nil,
        onExit: @escaping @Sendable (String) -> Void
    ) throws {
        let args = Self.buildAppArguments(
            serial: device.serial,
            app: app,
            settings: settings,
            landscape: landscape,
            forceRestart: forceRestart,
            transport: device.transport
        )

        let process = Process()
        process.executableURL = URL(fileURLWithPath: tools.scrcpyPath)
        process.arguments = args

        var env = ProcessInfo.processInfo.environment
        env["ADB"] = tools.adbPath
        env.removeValue(forKey: "SCRCPY_SERVER_PATH")
        process.environment = env

        let nullOut = FileHandle.nullDevice
        process.standardOutput = nullOut
        process.standardError = nullOut

        let pkg = app.packageName
        process.terminationHandler = { [weak self] proc in
            self?.removeProcess(proc, for: pkg)
            onExit(pkg)
        }

        try process.run()
        addProcess(process, for: pkg)
    }

    public func launchFullDeX(device: PhoneDevice, cjkEnabled: Bool) throws {
        let process = Process()
        if let dexPath = tools.dexScriptPath {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            var args = ["bash", dexPath, "code"]
            if cjkEnabled { args.append("--cjk") }
            process.arguments = args
        } else {
            process.executableURL = URL(fileURLWithPath: tools.scrcpyPath)
            var args = [
                "-s", device.serial,
                "--new-display=1600x900/160",
                "--flex-display",
                "--no-vd-destroy-content",
                "--keyboard=uhid",
                "--mouse=uhid",
                "--mouse-bind=++++:bhsn",
                "--display-ime-policy=\(cjkEnabled ? "local" : "hide")",
                "--window-title=Galaxy DeX",
                "--shortcut-mod=lsuper",
                "--keep-active",
                "--disable-screensaver",
                "--max-fps=60",
                "--video-bit-rate=\(device.transport == .wifi ? 8 : 16)M"
            ]
            if device.transport == .usb { args.append("--stay-awake") }
            process.arguments = args
        }

        var env = ProcessInfo.processInfo.environment
        env["ADB"] = tools.adbPath
        env["DEX_NO_TUI"] = "1"
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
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

    public func stopApp(_ packageName: String) {
        lock.lock()
        let procs = runningProcesses[packageName] ?? []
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

    private func addProcess(_ proc: Process, for pkg: String) {
        lock.lock()
        runningProcesses[pkg, default: []].append(proc)
        lock.unlock()
    }

    private func removeProcess(_ proc: Process, for pkg: String) {
        lock.lock()
        runningProcesses[pkg]?.removeAll { $0 === proc }
        if runningProcesses[pkg]?.isEmpty == true {
            runningProcesses.removeValue(forKey: pkg)
        }
        lock.unlock()
    }
}
