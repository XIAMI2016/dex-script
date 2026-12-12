import Darwin
import Foundation

public actor UsbTetheringService {
    private let tools: DexToolPaths
    private let remoteBinaryPath = "/data/local/tmp/dexbar-proxy"
    private let abstractSocketName = "dexbar-proxy"

    private var activeSerial: String?
    private var activeLocalPort: Int?
    private var proxyProcess: Process?
    private var savedProxySnapshots: [MacServiceProxySnapshot] = []
    private var isStopping = false

    public init(tools: DexToolPaths) {
        self.tools = tools
    }

    public func start(
        serial: String,
        localPort: Int,
        usePhoneVpn: Bool,
        configureSystemProxy: Bool,
        onUnexpectedExit: @escaping @Sendable () -> Void
    ) async throws -> UsbProxyStatus {
        await stop()

        guard let localBinaryPath = tools.usbProxyBinaryPath,
              FileManager.default.isReadableFile(atPath: localBinaryPath) else {
            throw UsbTetheringError.proxyBinaryMissing
        }

        try await pushBinaryIfNeeded(serial: serial, localPath: localBinaryPath)

        // Terminate any stale phone-side proxy process left over from a previous crash
        _ = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "shell", "pkill -x dexbar-proxy 2>/dev/null || true"],
            timeout: 4
        )

        var remoteArgs = "\(remoteBinaryPath) --socket \(abstractSocketName)"
        if !usePhoneVpn {
            remoteArgs += " --bypass-vpn"
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: tools.adbPath)
        proc.arguments = ["-s", serial, "shell", remoteArgs]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe
        proc.standardInput = FileHandle.nullDevice

        final class ReadyBox: @unchecked Sendable {
            private let lock = NSLock()
            private var resolved = false
            private var continuation: CheckedContinuation<Result<Void, Error>, Never>?
            private var outputBuffer = ""
            private var errorBuffer = ""

            func setContinuation(_ c: CheckedContinuation<Result<Void, Error>, Never>) {
                lock.lock()
                if resolved {
                    lock.unlock()
                    c.resume(returning: .success(()))
                    return
                }
                continuation = c
                lock.unlock()
            }

            func appendStdout(_ text: String) {
                lock.lock()
                outputBuffer += text
                let ready = outputBuffer.contains("DEXBAR_PROXY_READY")
                let c = ready && !resolved ? continuation : nil
                if ready && !resolved {
                    resolved = true
                    continuation = nil
                }
                lock.unlock()
                c?.resume(returning: .success(()))
            }

            func appendStderr(_ text: String) {
                lock.lock()
                errorBuffer += text
                lock.unlock()
            }

            func fail(_ error: Error) {
                lock.lock()
                let c = !resolved ? continuation : nil
                let errText = errorBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !resolved {
                    resolved = true
                    continuation = nil
                }
                lock.unlock()
                if let c {
                    if !errText.isEmpty {
                        c.resume(returning: .failure(UsbTetheringError.proxyStartFailed(errText)))
                    } else {
                        c.resume(returning: .failure(error))
                    }
                }
            }
        }

        let readyBox = ReadyBox()
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            if let text = String(data: data, encoding: .utf8) {
                readyBox.appendStdout(text)
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            if let text = String(data: data, encoding: .utf8) {
                readyBox.appendStderr(text)
            }
        }

        proc.terminationHandler = { [weak self] _ in
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            readyBox.fail(UsbTetheringError.proxyStartFailed("进程已退出"))
            Task { [weak self] in
                await self?.handleProcessTerminated(onUnexpectedExit: onUnexpectedExit)
            }
        }

        do {
            try proc.run()
        } catch {
            throw UsbTetheringError.proxyStartFailed(error.localizedDescription)
        }

        self.proxyProcess = proc
        self.activeSerial = serial
        self.isStopping = false

        let readyResult: Result<Void, Error> = await withCheckedContinuation { continuation in
            readyBox.setContinuation(continuation)
            Task {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                readyBox.fail(UsbTetheringError.proxyStartFailed("等待就绪超时"))
            }
        }

        if case .failure(let err) = readyResult {
            await stop()
            throw err
        }

        let fwdRes = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "forward", "tcp:\(localPort)", "localabstract:\(abstractSocketName)"],
            timeout: 5
        )
        guard fwdRes.exitCode == 0 else {
            await stop()
            let errText = fwdRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw UsbTetheringError.forwardFailed(errText)
        }
        self.activeLocalPort = localPort

        // Verify local TCP port accepts connections
        var reachable = false
        for _ in 0..<6 {
            if Self.probeLocalPort(localPort) {
                reachable = true
                break
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        guard reachable else {
            await stop()
            throw UsbTetheringError.tunnelUnreachable
        }

        var appliedServices: [String] = []
        if configureSystemProxy {
            let applied = await MacSystemProxyService.applySystemProxy(host: "127.0.0.1", port: localPort)
            self.savedProxySnapshots = applied.snapshots
            appliedServices = applied.appliedServices
        }

        return .active(
            localPort: localPort,
            usePhoneVpn: usePhoneVpn,
            systemProxyApplied: !appliedServices.isEmpty,
            configuredServices: appliedServices
        )
    }

    public func stop() async {
        isStopping = true
        defer { isStopping = false }

        // 1. Always restore macOS system proxy first so Mac networking is never left broken.
        if !savedProxySnapshots.isEmpty {
            let snapshots = savedProxySnapshots
            savedProxySnapshots = []
            await MacSystemProxyService.restoreSystemProxy(snapshots: snapshots)
        }

        // 2. Terminate managed adb shell process
        if let proc = proxyProcess {
            proxyProcess = nil
            if proc.isRunning {
                proc.terminate()
            }
        }

        // 3. Best-effort remove adb forward & kill phone process
        if let serial = activeSerial {
            let port = activeLocalPort
            activeSerial = nil
            activeLocalPort = nil
            if let port {
                _ = await ShellRunner.run(
                    executable: tools.adbPath,
                    arguments: ["-s", serial, "forward", "--remove", "tcp:\(port)"],
                    timeout: 3
                )
            }
            _ = await ShellRunner.run(
                executable: tools.adbPath,
                arguments: ["-s", serial, "shell", "pkill -x dexbar-proxy 2>/dev/null || true"],
                timeout: 3
            )
        } else {
            activeLocalPort = nil
        }
    }

    private func handleProcessTerminated(onUnexpectedExit: @escaping @Sendable () -> Void) async {
        guard !isStopping, proxyProcess != nil else { return }
        await stop()
        onUnexpectedExit()
    }

    private func pushBinaryIfNeeded(serial: String, localPath: String) async throws {
        let localSize = (try? FileManager.default.attributesOfItem(atPath: localPath)[.size] as? NSNumber)?.int64Value ?? -1
        if localSize > 0 {
            let checkRes = await ShellRunner.run(
                executable: tools.adbPath,
                arguments: ["-s", serial, "shell", "stat -c %s \(remoteBinaryPath) 2>/dev/null || ls -l \(remoteBinaryPath) 2>/dev/null"],
                timeout: 4
            )
            let remoteOut = checkRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if remoteOut == String(localSize) {
                _ = await ShellRunner.run(
                    executable: tools.adbPath,
                    arguments: ["-s", serial, "shell", "chmod 755 \(remoteBinaryPath)"],
                    timeout: 3
                )
                return
            }
        }

        let pushRes = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "push", localPath, remoteBinaryPath],
            timeout: 20
        )
        guard pushRes.exitCode == 0 else {
            let errText = (pushRes.stderr.isEmpty ? pushRes.stdout : pushRes.stderr)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw UsbTetheringError.pushFailed(errText)
        }
        _ = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "shell", "chmod 755 \(remoteBinaryPath)"],
            timeout: 4
        )
    }

    private static func probeLocalPort(_ port: Int) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return res == 0
    }
}
