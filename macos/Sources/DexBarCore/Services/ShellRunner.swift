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
        private var outData = Data()
        private var errData = Data()

        func appendOut(_ chunk: Data) {
            lock.lock()
            outData.append(chunk)
            lock.unlock()
        }

        func appendErr(_ chunk: Data) {
            lock.lock()
            errData.append(chunk)
            lock.unlock()
        }

        func markTimeoutIfActive() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return false }
            timedOut = true
            return true
        }

        func claimFinish() -> (claimed: Bool, timedOut: Bool, out: Data, err: Data) {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return (false, timedOut, Data(), Data()) }
            finished = true
            return (true, timedOut, outData, errData)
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

            let outHandle = outPipe.fileHandleForReading
            let errHandle = errPipe.fileHandleForReading
            let state = RunState()

            func finish(exitCode: Int32) {
                outHandle.readabilityHandler = nil
                errHandle.readabilityHandler = nil
                let res = state.claimFinish()
                guard res.claimed else { return }
                let stdout = String(data: res.out, encoding: .utf8) ?? ""
                let stderr = String(data: res.err, encoding: .utf8) ?? ""
                continuation.resume(returning: ShellResult(
                    exitCode: exitCode,
                    stdout: stdout,
                    stderr: stderr,
                    timedOut: res.timedOut
                ))
            }

            outHandle.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    state.appendOut(chunk)
                }
            }
            errHandle.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    state.appendErr(chunk)
                }
            }

            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler {
                guard state.markTimeoutIfActive() else { return }
                if process.isRunning {
                    process.terminate()
                    let pid = process.processIdentifier
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.3) {
                        if process.isRunning && pid > 0 {
                            kill(pid, SIGKILL)
                        }
                        finish(exitCode: -1)
                    }
                } else {
                    finish(exitCode: -1)
                }
            }
            timer.resume()

            process.terminationHandler = { proc in
                timer.cancel()
                // Allow a brief grace period for pipes to flush, then finish even if a forked
                // child daemon (such as `adb fork-server`) still holds the pipe write FD open.
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.08) {
                    finish(exitCode: proc.terminationStatus)
                }
            }

            do {
                try process.run()
            } catch {
                timer.cancel()
                state.appendErr(Data(error.localizedDescription.utf8))
                finish(exitCode: -1)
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

            let outHandle = outPipe.fileHandleForReading
            let errHandle = errPipe.fileHandleForReading
            let state = RunState()

            func finish(exitCode: Int32) {
                outHandle.readabilityHandler = nil
                errHandle.readabilityHandler = nil
                let res = state.claimFinish()
                guard res.claimed else { return }
                continuation.resume(returning: exitCode == 0 && !res.out.isEmpty ? res.out : nil)
            }

            outHandle.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    state.appendOut(chunk)
                }
            }
            errHandle.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                }
            }

            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler {
                guard state.markTimeoutIfActive() else { return }
                if process.isRunning {
                    process.terminate()
                    let pid = process.processIdentifier
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.3) {
                        if process.isRunning && pid > 0 {
                            kill(pid, SIGKILL)
                        }
                        finish(exitCode: -1)
                    }
                } else {
                    finish(exitCode: -1)
                }
            }
            timer.resume()

            process.terminationHandler = { proc in
                timer.cancel()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.08) {
                    finish(exitCode: proc.terminationStatus)
                }
            }

            do {
                try process.run()
            } catch {
                timer.cancel()
                finish(exitCode: -1)
            }
        }
    }
}
