import Darwin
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
    public let usbProxyBinaryPath: String?
    public let configDir: URL
    public let iconCacheDir: URL
    public let wrapperCacheDir: URL
    public let thumbnailCacheDir: URL

    public var syncBackupDir: URL {
        thumbnailCacheDir.deletingLastPathComponent().appendingPathComponent("sync-backups")
    }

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

        let execDir = Bundle.main.executableURL?.deletingLastPathComponent()
        let proxyCandidates: [String] = [
            env["DEX_USB_PROXY_BIN"],
            Bundle.main.resourceURL?.appendingPathComponent("dexbar-proxy-arm64").path,
            execDir?.deletingLastPathComponent().appendingPathComponent("Resources/dexbar-proxy-arm64").path,
            execDir?.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/dexbar-proxy-arm64").path,
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Resources/dexbar-proxy-arm64").path,
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("macos/Resources/dexbar-proxy-arm64").path,
            dexHome.appendingPathComponent("dexbar-proxy-arm64").path
        ].compactMap { $0 }
        let usbProxyBinary = proxyCandidates.first { fm.isReadableFile(atPath: $0) }

        let configDir = env["DEX_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".config/dex")
        let iconCacheDir = home.appendingPathComponent(".cache/dex-menubar/icons")
        let wrapperCacheDir = home.appendingPathComponent(".cache/dex-menubar/wrappers")
        let thumbnailCacheDir = home.appendingPathComponent(".cache/dex-menubar/thumbnails")

        return DexToolPaths(
            adbPath: adb,
            scrcpyPath: scrcpy,
            scrcpyServerPath: scrcpyServer,
            dexScriptPath: dexScript,
            usbProxyBinaryPath: usbProxyBinary,
            configDir: configDir,
            iconCacheDir: iconCacheDir,
            wrapperCacheDir: wrapperCacheDir,
            thumbnailCacheDir: thumbnailCacheDir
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

    private final class CancellableProcessBox: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        func setProcess(_ proc: Process) {
            lock.lock()
            let alreadyCancelled = cancelled
            process = proc
            lock.unlock()
            if alreadyCancelled {
                terminateProcess(proc)
            }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let proc = process
            lock.unlock()
            if let proc {
                terminateProcess(proc)
            }
        }

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        private func terminateProcess(_ proc: Process) {
            guard proc.isRunning else { return }
            proc.terminate()
            let pid = proc.processIdentifier
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.3) {
                if proc.isRunning && pid > 0 {
                    kill(pid, SIGKILL)
                }
            }
        }
    }

    /// Runs a long-lived process with real-time output streaming and Swift Task cancellation support.
    /// When `usePTY` is true, allocates a pseudo-terminal via `openpty` so tools like `adb push`/`pull`
    /// emit live progress percentages even without an interactive terminal.
    public static func runStreaming(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        usePTY: Bool = false,
        onOutputChunk: @escaping @Sendable (String) -> Void
    ) async -> ShellResult {
        let box = CancellableProcessBox()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice

                var env = ProcessInfo.processInfo.environment
                if let environment {
                    for (k, v) in environment {
                        env[k] = v
                    }
                }
                process.environment = env

                let state = RunState()
                var readHandles: [FileHandle] = []
                var slaveHandleToCloseAfterLaunch: FileHandle?

                if usePTY {
                    var masterFD: Int32 = -1
                    var slaveFD: Int32 = -1
                    var winSize = winsize(ws_row: 40, ws_col: 120, ws_xpixel: 0, ws_ypixel: 0)
                    if openpty(&masterFD, &slaveFD, nil, nil, &winSize) == 0 {
                        let masterHandle = FileHandle(fileDescriptor: masterFD, closeOnDealloc: true)
                        let slaveHandle = FileHandle(fileDescriptor: slaveFD, closeOnDealloc: true)
                        process.standardOutput = slaveHandle
                        process.standardError = slaveHandle
                        readHandles = [masterHandle]
                        slaveHandleToCloseAfterLaunch = slaveHandle
                    }
                }

                if readHandles.isEmpty {
                    let outPipe = Pipe()
                    let errPipe = Pipe()
                    process.standardOutput = outPipe
                    process.standardError = errPipe
                    readHandles = [outPipe.fileHandleForReading, errPipe.fileHandleForReading]
                }

                func finish(exitCode: Int32) {
                    for handle in readHandles {
                        handle.readabilityHandler = nil
                    }
                    let res = state.claimFinish()
                    guard res.claimed else { return }
                    let stdout = String(data: res.out, encoding: .utf8) ?? ""
                    let stderr = String(data: res.err, encoding: .utf8) ?? ""
                    continuation.resume(returning: ShellResult(
                        exitCode: box.isCancelled ? -2 : exitCode,
                        stdout: stdout,
                        stderr: stderr,
                        timedOut: false
                    ))
                }

                for (idx, handle) in readHandles.enumerated() {
                    let isErr = !usePTY && idx == 1
                    handle.readabilityHandler = { fh in
                        // Use POSIX read() directly to avoid NSFileHandleOperationException on PTY EIO.
                        var buffer = [UInt8](repeating: 0, count: 4096)
                        let count = Darwin.read(fh.fileDescriptor, &buffer, buffer.count)
                        if count <= 0 {
                            fh.readabilityHandler = nil
                            return
                        }
                        let chunk = Data(buffer[0..<count])
                        if isErr {
                            state.appendErr(chunk)
                        } else {
                            state.appendOut(chunk)
                        }
                        if let text = String(data: chunk, encoding: .utf8), !text.isEmpty {
                            onOutputChunk(text)
                        }
                    }
                }

                process.terminationHandler = { proc in
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.08) {
                        finish(exitCode: proc.terminationStatus)
                    }
                }

                box.setProcess(process)
                if box.isCancelled {
                    try? slaveHandleToCloseAfterLaunch?.close()
                    finish(exitCode: -2)
                    return
                }

                do {
                    try process.run()
                    try? slaveHandleToCloseAfterLaunch?.close()
                } catch {
                    try? slaveHandleToCloseAfterLaunch?.close()
                    state.appendErr(Data(error.localizedDescription.utf8))
                    finish(exitCode: -1)
                }
            }
        } onCancel: {
            box.cancel()
        }
    }
}
