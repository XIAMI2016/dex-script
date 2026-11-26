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
            return "连接 scrcpy 屏幕控制通道失败"
        case .sendFailed:
            return "发送屏幕电源指令失败"
        }
    }
}

/// Controls the device's physical display power (equivalent to scrcpy's Cmd+O / Cmd+Shift+O)
/// via a lightweight control-only scrcpy-server session (no video, no audio, no window).
public actor ScrcpyDisplayPowerService {
    private static let remoteServerPath = "/data/local/tmp/scrcpy-server-dexbar.jar"
    /// Official scrcpy `SC_CONTROL_MSG_TYPE_SET_DISPLAY_POWER` opcode.
    public static let setDisplayPowerMessageType: UInt8 = 10

    private struct Session {
        let serial: String
        let localPort: UInt16
        let process: Process
        let socketFD: Int32
    }

    private let tools: DexToolPaths
    private var cachedVersion: String?
    private var pushedSerials: Set<String> = []
    private var activeSession: Session?

    public init(tools: DexToolPaths) {
        self.tools = tools
    }

    /// Builds the 2-byte scrcpy control packet for `TYPE_SET_DISPLAY_POWER`.
    public static func buildDisplayPowerPacket(on: Bool) -> [UInt8] {
        [setDisplayPowerMessageType, on ? 0x01 : 0x00]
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

    public func setDisplayPower(serial: String, on: Bool) async throws {
        let packet = Self.buildDisplayPowerPacket(on: on)

        // Reuse existing session if still healthy
        if let session = activeSession, session.serial == serial, session.process.isRunning {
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

    public func disconnect() async {
        await teardownSession()
    }

    private func establishSession(serial: String) async throws -> Session {
        guard let serverPath = tools.scrcpyServerPath else {
            throw DisplayPowerError.serverBinaryMissing
        }
        let version = try await resolveVersion()

        if !pushedSerials.contains(serial) {
            let pushRes = await ShellRunner.run(
                executable: tools.adbPath,
                arguments: ["-s", serial, "push", serverPath, Self.remoteServerPath],
                timeout: 10
            )
            guard pushRes.exitCode == 0 else {
                let msg = pushRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw DisplayPowerError.pushFailed(msg.isEmpty ? "exit \(pushRes.exitCode)" : msg)
            }
            pushedSerials.insert(serial)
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

        let process = Process()
        process.executableURL = URL(fileURLWithPath: tools.adbPath)
        process.arguments = [
            "-s", serial,
            "shell",
            "CLASSPATH=\(Self.remoteServerPath)",
            "app_process",
            "/",
            "com.genymobile.scrcpy.Server",
            version,
            "scid=\(scid)",
            "log_level=error",
            "video=false",
            "audio=false",
            "control=true",
            "send_device_meta=false",
            "send_dummy_byte=true",
            "cleanup=false",
            "power_on=false",
            "tunnel_forward=true"
        ]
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
                return Session(serial: serial, localPort: port, process: process, socketFD: fd)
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
        Darwin.close(session.socketFD)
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

        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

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
        bytes.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.baseAddress else { return false }
            let sent = Darwin.send(fd, ptr, bytes.count, 0)
            return sent == bytes.count
        }
    }
}
