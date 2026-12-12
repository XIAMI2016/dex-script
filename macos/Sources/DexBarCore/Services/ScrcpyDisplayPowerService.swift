import Darwin
import Foundation

public enum DisplayPowerError: LocalizedError {
    case serverBinaryMissing
    case versionDetectionFailed
    case pushFailed(String)
    case forwardFailed(String)
    case connectFailed
    case sendFailed

    public var errorDescription: String? {
        switch self {
        case .serverBinaryMissing:
            return "未找到 scrcpy-server 组件"
        case .versionDetectionFailed:
            return "无法识别 scrcpy 版本"
        case .pushFailed(let detail):
            return "推送 scrcpy-server 失败：\(detail)"
        case .forwardFailed(let detail):
            return "建立 adb 控制端口转发失败：\(detail)"
        case .connectFailed:
            return "连接 scrcpy 控制通道失败"
        case .sendFailed:
            return "发送控制指令失败"
        }
    }
}

public enum ScrcpyDeviceMessage: Equatable, Sendable {
    case clipboard(String)
    case ackClipboard(UInt64)
    case uhidOutput(id: UInt16, data: Data)
}

public enum ScrcpyDeviceMessageDecodeError: Error, Equatable, Sendable {
    case unknownMessageType(UInt8)
    case payloadTooLarge(UInt32)
}

/// Multiplexes physical display power (Cmd+O / Cmd+Shift+O) and bidirectional clipboard sync
/// over a single lightweight control-only `scrcpy-server` session (`video=false`, `audio=false`, `control=true`).
public actor ScrcpyDisplayPowerService {
    private static let remoteServerPath = "/data/local/tmp/scrcpy-server-dexbar.jar"

    /// Official scrcpy `ControlMessage` opcodes.
    public static let getClipboardMessageType: UInt8 = 8
    public static let setClipboardMessageType: UInt8 = 9
    public static let setDisplayPowerMessageType: UInt8 = 10

    /// Official scrcpy `DeviceMessage` opcodes.
    public static let deviceClipboardMessageType: UInt8 = 0
    public static let deviceAckClipboardMessageType: UInt8 = 1
    public static let deviceUhidOutputMessageType: UInt8 = 2

    /// Matches scrcpy client `(1 << 18) - 14` control message text cap (262,130 bytes)
    /// and server `CLIPBOARD_TEXT_MAX_LENGTH` (`(1 << 18) - 5` = 262,139 bytes).
    public static let maxSetClipboardTextBytes: Int = (1 << 18) - 14
    public static let maxDeviceClipboardPayloadBytes: UInt32 = 1_048_576

    private final class SocketReader: @unchecked Sendable {
        let fd: Int32
        private let source: DispatchSourceRead
        private let lock = NSLock()
        private var closed = false
        private var buffer = Data()

        var isClosed: Bool {
            lock.lock()
            defer { lock.unlock() }
            return closed
        }

        init(
            fd: Int32,
            queue: DispatchQueue,
            onClipboard: @escaping @Sendable (String) -> Void,
            onDisconnect: @escaping @Sendable () -> Void
        ) {
            self.fd = fd
            let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            self.source = src

            src.setEventHandler { [weak self] in
                guard let self else { return }
                var temp = [UInt8](repeating: 0, count: 16_384)
                var peerClosedOrFailed = false

                while true {
                    let n = temp.withUnsafeMutableBytes { rawBuf -> Int in
                        guard let base = rawBuf.baseAddress else { return -1 }
                        return Darwin.recv(fd, base, rawBuf.count, MSG_DONTWAIT)
                    }
                    if n > 0 {
                        self.buffer.append(contentsOf: temp[0..<n])
                    } else if n == 0 {
                        peerClosedOrFailed = true
                        break
                    } else {
                        let err = Darwin.errno
                        if err == EINTR {
                            continue
                        }
                        if err == EAGAIN || err == EWOULDBLOCK {
                            break
                        }
                        peerClosedOrFailed = true
                        break
                    }
                }

                if !self.buffer.isEmpty {
                    do {
                        let messages = try ScrcpyDisplayPowerService.decodeDeviceMessages(from: &self.buffer)
                        for msg in messages {
                            if case .clipboard(let text) = msg {
                                onClipboard(text)
                            }
                        }
                    } catch {
                        peerClosedOrFailed = true
                    }
                }

                if peerClosedOrFailed {
                    self.stop()
                    onDisconnect()
                }
            }

            src.setCancelHandler {
                Darwin.close(fd)
            }

            src.resume()
        }

        func stop() {
            lock.lock()
            let alreadyClosed = closed
            closed = true
            lock.unlock()
            guard !alreadyClosed else { return }
            _ = Darwin.shutdown(fd, SHUT_RDWR)
            source.cancel()
        }
    }

    private struct Session {
        let id: UUID
        let serial: String
        let localPort: UInt16
        let process: Process
        let socketFD: Int32
        let clipboardAutosync: Bool
        let reader: SocketReader
    }

    private let tools: DexToolPaths
    private let readQueue = DispatchQueue(label: "com.dexbar.scrcpy.control.read", qos: .utility)
    private var cachedVersion: String?
    private var activeSession: Session?
    private var clipboardAutosyncEnabled: Bool = true
    private var onClipboardReceived: (@Sendable (String) -> Void)?
    private var onSessionDisconnected: (@Sendable (String) -> Void)?

    public init(tools: DexToolPaths) {
        self.tools = tools
    }

    // MARK: - Pure Packet Builders & Parsers

    /// Builds the `adb shell app_process` arguments for the control-only `scrcpy-server` session.
    /// Uses `cleanup=true` so an abrupt USB/Wi-Fi disconnect restores normal physical display power mode.
    public static func buildServerArguments(
        serial: String,
        version: String,
        scid: String,
        clipboardAutosync: Bool
    ) -> [String] {
        [
            "-s", serial,
            "shell",
            "CLASSPATH=\(remoteServerPath)",
            "app_process",
            "/",
            "com.genymobile.scrcpy.Server",
            version,
            "scid=\(scid)",
            "log_level=error",
            "video=false",
            "audio=false",
            "control=true",
            "clipboard_autosync=\(clipboardAutosync ? "true" : "false")",
            "send_device_meta=false",
            "send_dummy_byte=true",
            "cleanup=true",
            "power_on=false",
            "tunnel_forward=true"
        ]
    }

    /// Builds the 2-byte scrcpy control packet for `TYPE_SET_DISPLAY_POWER`.
    public static func buildDisplayPowerPacket(on: Bool) -> [UInt8] {
        [setDisplayPowerMessageType, on ? 0x01 : 0x00]
    }

    /// Truncates `text` to at most `maxBytes` UTF-8 bytes without splitting multi-byte code points.
    public static func truncateUTF8(_ text: String, maxBytes: Int) -> Data {
        guard maxBytes > 0 else { return Data() }
        let raw = Array(text.utf8)
        guard raw.count > maxBytes else { return Data(raw) }
        var cut = maxBytes
        while cut > 0 && (raw[cut] & 0xC0) == 0x80 {
            cut -= 1
        }
        // Validate boundary in case of 4-byte sequence start near cut
        while cut > 0, String(bytes: raw[0..<cut], encoding: .utf8) == nil {
            cut -= 1
        }
        return Data(raw[0..<cut])
    }

    /// Builds the scrcpy control packet for `TYPE_SET_CLIPBOARD` (`0x09`):
    /// `[1B opcode][8B sequence BE][1B paste][4B length BE][UTF-8 bytes]`.
    public static func buildSetClipboardPacket(
        text: String,
        sequence: UInt64,
        paste: Bool = false,
        maxTextBytes: Int = maxSetClipboardTextBytes
    ) -> [UInt8] {
        let utf8Data = truncateUTF8(text, maxBytes: maxTextBytes)
        let length = UInt32(utf8Data.count)
        var packet = [UInt8]()
        packet.reserveCapacity(14 + utf8Data.count)
        packet.append(setClipboardMessageType)

        let seqBE = sequence.bigEndian
        withUnsafeBytes(of: seqBE) { packet.append(contentsOf: $0) }

        packet.append(paste ? 0x01 : 0x00)

        let lenBE = length.bigEndian
        withUnsafeBytes(of: lenBE) { packet.append(contentsOf: $0) }

        packet.append(contentsOf: utf8Data)
        return packet
    }

    /// Incrementally decodes complete `ScrcpyDeviceMessage` frames from `buffer`,
    /// leaving any trailing partial frame intact for the next socket read.
    public static func decodeDeviceMessages(from buffer: inout Data) throws -> [ScrcpyDeviceMessage] {
        var results: [ScrcpyDeviceMessage] = []
        var offset = 0
        let total = buffer.count

        func readU16BE(at pos: Int) -> UInt16 {
            let b0 = UInt16(buffer[buffer.startIndex + pos])
            let b1 = UInt16(buffer[buffer.startIndex + pos + 1])
            return (b0 << 8) | b1
        }

        func readU32BE(at pos: Int) -> UInt32 {
            let b0 = UInt32(buffer[buffer.startIndex + pos])
            let b1 = UInt32(buffer[buffer.startIndex + pos + 1])
            let b2 = UInt32(buffer[buffer.startIndex + pos + 2])
            let b3 = UInt32(buffer[buffer.startIndex + pos + 3])
            return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
        }

        func readU64BE(at pos: Int) -> UInt64 {
            let hi = UInt64(readU32BE(at: pos))
            let lo = UInt64(readU32BE(at: pos + 4))
            return (hi << 32) | lo
        }

        while offset < total {
            let type = buffer[buffer.startIndex + offset]
            switch type {
            case deviceClipboardMessageType:
                guard total - offset >= 5 else {
                    consumeBuffer(&buffer, count: offset)
                    return results
                }
                let len = readU32BE(at: offset + 1)
                if len > maxDeviceClipboardPayloadBytes {
                    throw ScrcpyDeviceMessageDecodeError.payloadTooLarge(len)
                }
                let frameLen = 5 + Int(len)
                guard total - offset >= frameLen else {
                    consumeBuffer(&buffer, count: offset)
                    return results
                }
                let payloadStart = buffer.startIndex + offset + 5
                let payloadEnd = payloadStart + Int(len)
                let text = String(decoding: buffer[payloadStart..<payloadEnd], as: UTF8.self)
                results.append(.clipboard(text))
                offset += frameLen

            case deviceAckClipboardMessageType:
                guard total - offset >= 9 else {
                    consumeBuffer(&buffer, count: offset)
                    return results
                }
                let seq = readU64BE(at: offset + 1)
                results.append(.ackClipboard(seq))
                offset += 9

            case deviceUhidOutputMessageType:
                guard total - offset >= 5 else {
                    consumeBuffer(&buffer, count: offset)
                    return results
                }
                let id = readU16BE(at: offset + 1)
                let size = readU16BE(at: offset + 3)
                let frameLen = 5 + Int(size)
                guard total - offset >= frameLen else {
                    consumeBuffer(&buffer, count: offset)
                    return results
                }
                let payloadStart = buffer.startIndex + offset + 5
                let payloadEnd = payloadStart + Int(size)
                results.append(.uhidOutput(id: id, data: Data(buffer[payloadStart..<payloadEnd])))
                offset += frameLen

            default:
                throw ScrcpyDeviceMessageDecodeError.unknownMessageType(type)
            }
        }

        consumeBuffer(&buffer, count: offset)
        return results
    }

    private static func consumeBuffer(_ buffer: inout Data, count: Int) {
        guard count > 0 else { return }
        if count >= buffer.count {
            buffer.removeAll(keepingCapacity: true)
        } else {
            buffer = Data(buffer.dropFirst(count))
        }
    }

    /// Parses the version string from `scrcpy --version` output (e.g. `scrcpy 5.0.1 <...>` -> `5.0.1`).
    public static func parseScrcpyVersion(_ output: String) -> String? {
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.lowercased().hasPrefix("scrcpy ") else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.count >= 2 {
                let ver = String(parts[1])
                if ver.first?.isNumber == true {
                    return ver
                }
            }
        }
        return nil
    }

    // MARK: - Event Handlers & Session Management

    public func setEventHandlers(
        onClipboard: (@Sendable (String) -> Void)?,
        onDisconnected: (@Sendable (String) -> Void)? = nil
    ) {
        self.onClipboardReceived = onClipboard
        self.onSessionDisconnected = onDisconnected
    }

    /// Configures whether the control-only `scrcpy-server` pushes phone clipboard changes (`clipboard_autosync`),
    /// and tears down any active session when `connectIfNeeded` is `false` (e.g. phone sleeping/Doze or disconnected)
    /// so no lingering `app_process` or `adb forward` tunnel prevents deep sleep.
    public func configureClipboardAutosync(
        enabled: Bool,
        serial: String?,
        connectIfNeeded: Bool
    ) async {
        clipboardAutosyncEnabled = enabled

        guard connectIfNeeded, let serial else {
            if activeSession != nil {
                await teardownSession()
            }
            return
        }

        if let session = activeSession {
            let isHealthy = session.serial == serial
                && session.process.isRunning
                && !session.reader.isClosed
                && session.clipboardAutosync == enabled
            if isHealthy {
                return
            }
            await teardownSession()
        }

        _ = try? await ensureHealthySession(serial: serial)
    }

    public func hasHealthySession(for serial: String) -> Bool {
        guard let session = activeSession else { return false }
        return session.serial == serial && session.process.isRunning && !session.reader.isClosed
    }

    public func setDisplayPower(serial: String, on: Bool) async throws {
        let packet = Self.buildDisplayPowerPacket(on: on)
        try await sendControlPacket(serial: serial, packet: packet)
    }

    public func setClipboard(
        serial: String,
        text: String,
        sequence: UInt64,
        paste: Bool = false
    ) async throws {
        let packet = Self.buildSetClipboardPacket(text: text, sequence: sequence, paste: paste)
        try await sendControlPacket(serial: serial, packet: packet)
    }

    public func disconnect() async {
        await teardownSession()
    }

    private func sendControlPacket(serial: String, packet: [UInt8]) async throws {
        if let session = activeSession,
           session.serial == serial,
           session.process.isRunning,
           !session.reader.isClosed,
           session.clipboardAutosync == clipboardAutosyncEnabled {
            if Self.sendPacket(fd: session.socketFD, bytes: packet) {
                return
            }
            await teardownSession()
        } else if activeSession != nil {
            await teardownSession()
        }

        let session = try await establishSession(serial: serial)
        activeSession = session

        if !Self.sendPacket(fd: session.socketFD, bytes: packet) {
            await teardownSession()
            throw DisplayPowerError.sendFailed
        }
    }

    private func ensureHealthySession(serial: String) async throws -> Session {
        if let session = activeSession,
           session.serial == serial,
           session.process.isRunning,
           !session.reader.isClosed,
           session.clipboardAutosync == clipboardAutosyncEnabled {
            return session
        }
        if activeSession != nil {
            await teardownSession()
        }
        let session = try await establishSession(serial: serial)
        activeSession = session
        return session
    }

    private func deliverClipboard(_ text: String) {
        onClipboardReceived?(text)
    }

    private func handleReaderDisconnected(sessionID: UUID, serial: String) async {
        guard activeSession?.id == sessionID else { return }
        await teardownSession()
        onSessionDisconnected?(serial)
    }

    private func establishSession(serial: String) async throws -> Session {
        guard let serverPath = tools.scrcpyServerPath else {
            throw DisplayPowerError.serverBinaryMissing
        }
        let version = try await resolveVersion()

        let pushRes = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "push", serverPath, Self.remoteServerPath],
            timeout: 10
        )
        guard pushRes.exitCode == 0 else {
            let msg = pushRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw DisplayPowerError.pushFailed(msg.isEmpty ? "exit \(pushRes.exitCode)" : msg)
        }

        let scid = String(format: "%08x", UInt32.random(in: 1...0x7FFFFFFF))
        let abstractName = "localabstract:scrcpy_\(scid)"
        let fwdRes = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "forward", "tcp:0", abstractName],
            timeout: 5
        )
        let portStr = fwdRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fwdRes.exitCode == 0, let port = UInt16(portStr), port > 0 else {
            let msg = fwdRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw DisplayPowerError.forwardFailed(msg.isEmpty ? portStr : msg)
        }

        let autosyncFlag = clipboardAutosyncEnabled
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tools.adbPath)
        process.arguments = Self.buildServerArguments(
            serial: serial,
            version: version,
            scid: scid,
            clipboardAutosync: autosyncFlag
        )
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            _ = await ShellRunner.run(
                executable: tools.adbPath,
                arguments: ["-s", serial, "forward", "--remove", "tcp:\(port)"],
                timeout: 3
            )
            throw DisplayPowerError.connectFailed
        }

        // Wait for scrcpy-server to bind its abstract socket and send the 1-byte dummy handshake
        for _ in 0..<30 {
            if !process.isRunning {
                break
            }
            if let fd = Self.connectAndHandshake(port: port) {
                let sessionID = UUID()
                let reader = SocketReader(
                    fd: fd,
                    queue: readQueue,
                    onClipboard: { [weak self] text in
                        Task {
                            await self?.deliverClipboard(text)
                        }
                    },
                    onDisconnect: { [weak self] in
                        Task {
                            await self?.handleReaderDisconnected(sessionID: sessionID, serial: serial)
                        }
                    }
                )
                return Session(
                    id: sessionID,
                    serial: serial,
                    localPort: port,
                    process: process,
                    socketFD: fd,
                    clipboardAutosync: autosyncFlag,
                    reader: reader
                )
            }
            try? await Task.sleep(nanoseconds: 80_000_000)
        }

        if process.isRunning {
            process.terminate()
        }
        _ = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "forward", "--remove", "tcp:\(port)"],
            timeout: 3
        )
        throw DisplayPowerError.connectFailed
    }

    private func teardownSession() async {
        guard let session = activeSession else { return }
        activeSession = nil
        session.reader.stop()
        if session.process.isRunning {
            session.process.terminate()
        }
        _ = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", session.serial, "forward", "--remove", "tcp:\(session.localPort)"],
            timeout: 3
        )
    }

    private func resolveVersion() async throws -> String {
        if let cachedVersion {
            return cachedVersion
        }
        let res = await ShellRunner.run(
            executable: tools.scrcpyPath,
            arguments: ["--version"],
            timeout: 5
        )
        guard let ver = Self.parseScrcpyVersion(res.stdout + "\n" + res.stderr) else {
            throw DisplayPowerError.versionDetectionFailed
        }
        cachedVersion = ver
        return ver
    }

    private static func connectAndHandshake(port: UInt16) -> Int32? {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var rcvTimeout = timeval(tv_sec: 1, tv_usec: 0)
        var sndTimeout = timeval(tv_sec: 2, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &rcvTimeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sndTimeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let connectRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connectRes == 0 else {
            Darwin.close(fd)
            return nil
        }

        // Expect 1 dummy byte from scrcpy-server confirming the socket is accepted on the device
        var dummy: UInt8 = 0
        let n = Darwin.recv(fd, &dummy, 1, 0)
        guard n == 1 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    private static func sendPacket(fd: Int32, bytes: [UInt8]) -> Bool {
        guard !bytes.isEmpty else { return true }
        return bytes.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return false }
            var totalSent = 0
            while totalSent < bytes.count {
                let ptr = base.advanced(by: totalSent)
                let sent = Darwin.send(fd, ptr, bytes.count - totalSent, 0)
                if sent > 0 {
                    totalSent += sent
                } else if sent < 0 && Darwin.errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }
}
