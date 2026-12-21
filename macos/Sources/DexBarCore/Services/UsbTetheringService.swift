import CryptoKit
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
    private var activeSessionID: UInt64 = 0

    public init(tools: DexToolPaths) {
        self.tools = tools
    }

    public func start(
        serial: String,
        localPort: Int,
        usePhoneVpn: Bool,
        configureSystemProxy: Bool,
        onNetworkTypeChange: (@Sendable (PhoneNetworkType) -> Void)? = nil,
        onUnexpectedExit: @escaping @Sendable () -> Void
    ) async throws -> UsbProxyStatus {
        await stop()

        guard let localBinaryPath = tools.usbProxyBinaryPath,
              FileManager.default.isReadableFile(atPath: localBinaryPath) else {
            throw UsbTetheringError.proxyBinaryMissing
        }

        try await pushBinaryIfNeeded(serial: serial, localPath: localBinaryPath)

        // Terminate any stale phone-side proxy process left over from a previous crash/disconnect
        // and wait briefly for @dexbar-proxy abstract socket release.
        _ = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: [
                "-s", serial, "shell",
                "pkill -x dexbar-proxy 2>/dev/null || true; for i in 1 2 3 4 5; do pgrep -x dexbar-proxy >/dev/null 2>&1 || break; sleep 0.05; done; pkill -9 -x dexbar-proxy 2>/dev/null || true"
            ],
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
            private var outputLineBuffer = ""
            private var errorBuffer = ""
            private var lastReportedNetworkType: PhoneNetworkType?
            private let onNetworkTypeChange: (@Sendable (PhoneNetworkType) -> Void)?

            init(onNetworkTypeChange: (@Sendable (PhoneNetworkType) -> Void)?) {
                self.onNetworkTypeChange = onNetworkTypeChange
            }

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
                var readyContinuation: CheckedContinuation<Result<Void, Error>, Never>?
                var networkUpdates: [PhoneNetworkType] = []

                lock.lock()
                outputLineBuffer += text
                while let newlineRange = outputLineBuffer.rangeOfCharacter(from: .newlines) {
                    let line = String(outputLineBuffer[..<newlineRange.lowerBound])
                    outputLineBuffer.removeSubrange(..<newlineRange.upperBound)
                    if line.contains("DEXBAR_PROXY_READY"), !resolved {
                        resolved = true
                        readyContinuation = continuation
                        continuation = nil
                    } else if let networkType = UsbTetheringService.parseNetworkTypeLine(line) {
                        if lastReportedNetworkType != networkType {
                            lastReportedNetworkType = networkType
                            networkUpdates.append(networkType)
                        }
                    }
                }
                if !resolved, outputLineBuffer.contains("DEXBAR_PROXY_READY") {
                    resolved = true
                    readyContinuation = continuation
                    continuation = nil
                }
                lock.unlock()

                readyContinuation?.resume(returning: .success(()))
                if let onNetworkTypeChange {
                    for networkType in networkUpdates {
                        onNetworkTypeChange(networkType)
                    }
                }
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

        let readyBox = ReadyBox(onNetworkTypeChange: onNetworkTypeChange)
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

        activeSessionID &+= 1
        let sessionID = activeSessionID

        proc.terminationHandler = { [weak self] _ in
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            readyBox.fail(UsbTetheringError.proxyStartFailed("进程已退出"))
            Task { [weak self] in
                await self?.handleProcessTerminated(sessionID: sessionID, onUnexpectedExit: onUnexpectedExit)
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

        // Verify end-to-end tunnel reaches phone-side dexbar-proxy via SOCKS5 handshake
        var reachable = false
        for _ in 0..<8 {
            if Self.probeSocks5Tunnel(port: localPort, timeoutMs: 800) {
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

        // Guard against cable disconnect or stop() racing while system proxy was being applied
        guard self.activeSessionID == sessionID,
              self.proxyProcess === proc,
              proc.isRunning else {
            await stop()
            throw UsbTetheringError.proxyStartFailed("启动过程中连接已断开")
        }

        return .active(
            localPort: localPort,
            usePhoneVpn: usePhoneVpn,
            systemProxyApplied: !appliedServices.isEmpty,
            configuredServices: appliedServices
        )
    }

    public func stop() async {
        activeSessionID &+= 1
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

    public func isTunnelHealthy(serial: String, localPort: Int) async -> Bool {
        guard !isStopping,
              activeSerial == serial,
              activeLocalPort == localPort,
              let proc = proxyProcess,
              proc.isRunning else {
            return false
        }

        let fwdRes = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["forward", "--list"],
            timeout: 3
        )
        guard fwdRes.exitCode == 0,
              Self.parseForwardListHasMapping(
                fwdRes.stdout,
                serial: serial,
                localPort: localPort,
                socketName: abstractSocketName
              ) else {
            return false
        }

        return await Task.detached(priority: .utility) {
            Self.probeSocks5Tunnel(port: localPort, timeoutMs: 1200)
        }.value
    }

    public static func parseNetworkTypeLine(_ line: String) -> PhoneNetworkType? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "DEXBAR_NET:"
        guard trimmed.hasPrefix(prefix) else { return nil }
        let value = String(trimmed.dropFirst(prefix.count))
        return PhoneNetworkType.parse(proxyValue: value)
    }

    public static func parseForwardListHasMapping(
        _ output: String,
        serial: String,
        localPort: Int,
        socketName: String = "dexbar-proxy"
    ) -> Bool {
        let expectedLocal = "tcp:\(localPort)"
        let expectedRemote = "localabstract:\(socketName)"
        for rawLine in output.components(separatedBy: .newlines) {
            let parts = rawLine.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 3 else { continue }
            if String(parts[0]) == serial &&
               String(parts[1]) == expectedLocal &&
               String(parts[2]) == expectedRemote {
                return true
            }
        }
        return false
    }

    private func handleProcessTerminated(sessionID: UInt64, onUnexpectedExit: @escaping @Sendable () -> Void) async {
        guard !isStopping, activeSessionID == sessionID, proxyProcess != nil else { return }
        await stop()
        onUnexpectedExit()
    }

    private func pushBinaryIfNeeded(serial: String, localPath: String) async throws {
        if let localDigest = Self.fileSHA256(atPath: localPath) {
            let checkRes = await ShellRunner.run(
                executable: tools.adbPath,
                arguments: ["-s", serial, "shell", "sha256sum \(remoteBinaryPath) 2>/dev/null || true"],
                timeout: 4
            )
            let remoteDigest = checkRes.stdout
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(whereSeparator: { $0 == " " || $0 == "\t" })
                .first
                .map { String($0).lowercased() }
            if remoteDigest == localDigest {
                _ = await ShellRunner.run(
                    executable: tools.adbPath,
                    arguments: ["-s", serial, "shell", "chmod 755 \(remoteBinaryPath)"],
                    timeout: 3
                )
                return
            }
        } else {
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

    private static func fileSHA256(atPath path: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else {
            return nil
        }
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Performs an end-to-end SOCKS5 greeting handshake (`0x05 0x01 0x00` -> `0x05 0x00`)
    /// through `127.0.0.1:<port>`. Unlike a bare TCP `connect()`, this confirms that `adb forward`
    /// is actively routing to a live `dexbar-proxy` listening on the phone's abstract socket.
    public static func probeSocks5Tunnel(port: Int, timeoutMs: Int = 1000) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var tv = timeval(
            tv_sec: timeoutMs / 1000,
            tv_usec: __darwin_suseconds_t((timeoutMs % 1000) * 1000)
        )
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let connRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connRes == 0 else { return false }

        let greeting: [UInt8] = [0x05, 0x01, 0x00]
        let sent = greeting.withUnsafeBytes { buf in
            Darwin.send(fd, buf.baseAddress, buf.count, 0)
        }
        guard sent == greeting.count else { return false }

        var reply = [UInt8](repeating: 0, count: 2)
        var totalRead = 0
        while totalRead < 2 {
            let n = reply.withUnsafeMutableBytes { buf in
                Darwin.recv(fd, buf.baseAddress!.advanced(by: totalRead), 2 - totalRead, 0)
            }
            if n <= 0 {
                return false
            }
            totalRead += n
        }
        return reply[0] == 0x05 && reply[1] == 0x00
    }
}
