import Foundation

public struct ShellResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool
}

public struct DexToolPaths: Sendable {
    public let adbPath: String
    public let scrcpyPath: String
    public let scrcpyServerPath: String?
    public let dexScriptPath: String?
    public let configDir: URL
    public let iconCacheDir: URL
    public let wrapperCacheDir: URL

    public static func detect() -> DexToolPaths {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        let dexHome = env["DEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".local/share/dex")

        let adbCandidates = [
            env["DEX_ADB"],
            dexHome.appendingPathComponent("scrcpy/adb").path,
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb"
        ].compactMap { $0 }

        let scrcpyCandidates = [
            env["DEX_SCRCPY"],
            dexHome.appendingPathComponent("scrcpy/scrcpy").path,
            "/opt/homebrew/bin/scrcpy",
            "/usr/local/bin/scrcpy"
        ].compactMap { $0 }

        let dexCandidates = [
            home.appendingPathComponent(".local/bin/dex").path,
            "/opt/homebrew/bin/dex",
            "/usr/local/bin/dex"
        ]

        let fm = FileManager.default
        let adb = adbCandidates.first { fm.isExecutableFile(atPath: $0) }
            ?? dexHome.appendingPathComponent("scrcpy/adb").path
        let scrcpy = scrcpyCandidates.first { fm.isExecutableFile(atPath: $0) }
            ?? dexHome.appendingPathComponent("scrcpy/scrcpy").path
        let dexScript = dexCandidates.first { fm.isExecutableFile(atPath: $0) }

        let scrcpyURL = URL(fileURLWithPath: scrcpy)
        let resolvedScrcpyURL = scrcpyURL.resolvingSymlinksInPath()
        let serverCandidates: [String] = [
            env["SCRCPY_SERVER_PATH"],
            scrcpyURL.deletingLastPathComponent().appendingPathComponent("scrcpy-server").path,
            resolvedScrcpyURL.deletingLastPathComponent().appendingPathComponent("scrcpy-server").path,
            resolvedScrcpyURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("share/scrcpy/scrcpy-server").path,
            "/opt/homebrew/share/scrcpy/scrcpy-server",
            "/usr/local/share/scrcpy/scrcpy-server"
        ].compactMap { $0 }
        let scrcpyServer = serverCandidates.first { fm.isReadableFile(atPath: $0) }

        let configDir = env["DEX_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".config/dex")
        let iconCacheDir = home.appendingPathComponent(".cache/dex-menubar/icons")
        let wrapperCacheDir = home.appendingPathComponent(".cache/dex-menubar/wrappers")

        return DexToolPaths(
            adbPath: adb,
            scrcpyPath: scrcpy,
            scrcpyServerPath: scrcpyServer,
            dexScriptPath: dexScript,
            configDir: configDir,
            iconCacheDir: iconCacheDir,
            wrapperCacheDir: wrapperCacheDir
        )
    }
}

public enum ShellRunner {
    private final class RunState: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private var timedOut = false
        var outData = Data()
        var errData = Data()

        func markTimeoutIfActive() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return false }
            timedOut = true
            return true
        }

        func claimFinish() -> (claimed: Bool, timedOut: Bool) {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return (false, timedOut) }
            finished = true
            return (true, timedOut)
        }
    }

    public static func run(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeout: TimeInterval = 15
    ) async -> ShellResult {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments

            var env = ProcessInfo.processInfo.environment
            if let environment {
                for (k, v) in environment {
                    env[k] = v
                }
            }
            process.environment = env

            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe

            let state = RunState()
            let ioGroup = DispatchGroup()

            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler {
                if state.markTimeoutIfActive() && process.isRunning {
                    process.terminate()
                }
            }
            timer.resume()

            process.terminationHandler = { proc in
                timer.cancel()
                ioGroup.notify(queue: .global(qos: .utility)) {
                    let claimed = state.claimFinish()
                    if claimed.claimed {
                        let stdout = String(data: state.outData, encoding: .utf8) ?? ""
                        let stderr = String(data: state.errData, encoding: .utf8) ?? ""
                        continuation.resume(returning: ShellResult(
                            exitCode: proc.terminationStatus,
                            stdout: stdout,
                            stderr: stderr,
                            timedOut: claimed.timedOut
                        ))
                    }
                }
            }

            do {
                try process.run()
                // Drain stdout and stderr concurrently to prevent 64KB pipe deadlocks
                ioGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    state.outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    ioGroup.leave()
                }
                ioGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    state.errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    ioGroup.leave()
                }
            } catch {
                timer.cancel()
                if state.claimFinish().claimed {
                    continuation.resume(returning: ShellResult(
                        exitCode: -1,
                        stdout: "",
                        stderr: error.localizedDescription,
                        timedOut: false
                    ))
                }
            }
        }
    }

    public static func runData(
        executable: String,
        arguments: [String],
        timeout: TimeInterval = 10
    ) async -> Data? {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments

            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe

            let state = RunState()
            let ioGroup = DispatchGroup()

            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler {
                if state.markTimeoutIfActive() && process.isRunning {
                    process.terminate()
                }
            }
            timer.resume()

            process.terminationHandler = { proc in
                timer.cancel()
                ioGroup.notify(queue: .global(qos: .utility)) {
                    if state.claimFinish().claimed {
                        continuation.resume(returning: proc.terminationStatus == 0 && !state.outData.isEmpty ? state.outData : nil)
                    }
                }
            }

            do {
                try process.run()
                // Drain stdout and stderr concurrently to prevent 64KB pipe deadlocks
                ioGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    state.outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    ioGroup.leave()
                }
                ioGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    _ = errPipe.fileHandleForReading.readDataToEndOfFile()
                    ioGroup.leave()
                }
            } catch {
                timer.cancel()
                if state.claimFinish().claimed {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
