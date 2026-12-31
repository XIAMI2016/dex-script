import Foundation

public enum MacScreenshotMode: String, Equatable, Sendable {
    /// Interactive area selection (drag box; Space also switches to window).
    case selection
    /// Direct window selection (hover & click any Mac window).
    case window
    /// Immediate full-screen capture.
    case fullScreen
}

public enum ScreenshotTransferError: LocalizedError, Equatable, Sendable {
    case cancelled
    case captureFailed(String)
    case pushFailed(String)
    case mediaScanFailed(String)
    case intentFailed(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled:
            return "已取消截屏"
        case .captureFailed(let msg):
            return msg.isEmpty ? "截屏失败" : "截屏失败：\(msg)"
        case .pushFailed(let msg):
            return msg.isEmpty ? "推送截图到手机失败" : "推送截图到手机失败：\(msg)"
        case .mediaScanFailed(let msg):
            return msg.isEmpty ? "手机媒体库索引截图失败" : "手机媒体库索引截图失败：\(msg)"
        case .intentFailed(let msg):
            return msg.isEmpty ? "拉起手机应用分享失败" : "拉起手机应用分享失败：\(msg)"
        }
    }
}

public struct MacScreenshotSendResult: Equatable, Sendable {
    public let remotePath: String
    public let contentURI: String?
    public let packageName: String?

    public init(remotePath: String, contentURI: String?, packageName: String?) {
        self.remotePath = remotePath
        self.contentURI = contentURI
        self.packageName = packageName
    }
}

public final class ScreenshotTransferService: Sendable {
    public static let remoteScreenshotDir = "/storage/emulated/0/Download/dexbar/screenshots"

    public let tools: DexToolPaths

    public init(tools: DexToolPaths) {
        self.tools = tools
    }

    // MARK: - Mac Screenshot -> Phone (Download/dexbar/screenshots + optional App share)

    /// Captures a screenshot on Mac and pushes it directly to `/storage/emulated/0/Download/dexbar/screenshots`,
    /// triggering a MediaStore scan so it appears immediately in the phone's gallery and apps.
    public func captureMacToPhoneFolder(
        serial: String,
        mode: MacScreenshotMode = .selection
    ) async throws -> MacScreenshotSendResult {
        let remotePath = try await captureMacAndPushToPhone(serial: serial, mode: mode)
        let contentURI = try? await resolveMediaContentURI(serial: serial, remotePath: remotePath)
        return MacScreenshotSendResult(
            remotePath: remotePath,
            contentURI: contentURI,
            packageName: nil
        )
    }

    /// Captures a screenshot on Mac, pushes it to `/storage/emulated/0/Download/dexbar/screenshots`,
    /// indexes it in MediaStore to obtain a `content://` URI, and invokes `ACTION_SEND` targeting `packageName`.
    public func captureMacAndSendToPhoneApp(
        serial: String,
        packageName: String,
        displayID: Int? = nil,
        mode: MacScreenshotMode = .selection
    ) async throws -> MacScreenshotSendResult {
        let remotePath = try await captureMacAndPushToPhone(serial: serial, mode: mode)
        let contentURI = try await resolveMediaContentURI(serial: serial, remotePath: remotePath)

        try await sendImageIntent(
            serial: serial,
            contentURI: contentURI,
            packageName: packageName,
            displayID: displayID
        )

        return MacScreenshotSendResult(
            remotePath: remotePath,
            contentURI: contentURI,
            packageName: packageName
        )
    }

    private func captureMacAndPushToPhone(
        serial: String,
        mode: MacScreenshotMode
    ) async throws -> String {
        let timestamp = Self.timestampString()
        let fileName = "mac_\(timestamp).png"
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("dexbar_\(UUID().uuidString)_\(fileName)")
        defer {
            try? FileManager.default.removeItem(at: tempURL)
        }

        // 1. Capture on Mac using native screencapture
        let captureArgs = Self.buildCaptureArguments(mode: mode, outputPath: tempURL.path)
        let capRes = await ShellRunner.run(
            executable: "/usr/sbin/screencapture",
            arguments: captureArgs,
            timeout: 120
        )

        let fileExists = FileManager.default.fileExists(atPath: tempURL.path)
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: tempURL.path)[.size] as? Int) ?? 0
        if !fileExists || fileSize == 0 {
            if capRes.exitCode == 0 || capRes.exitCode == 1 {
                throw ScreenshotTransferError.cancelled
            }
            let err = capRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ScreenshotTransferError.captureFailed(err)
        }

        // 2. Push to phone's Download/dexbar/screenshots folder
        let remoteDir = Self.remoteScreenshotDir
        let remotePath = "\(remoteDir)/\(fileName)"

        _ = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "shell", "mkdir -p \(Self.shellQuote(remoteDir))"],
            timeout: 8
        )

        let pushRes = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "push", tempURL.path, remotePath],
            timeout: 20
        )
        guard pushRes.exitCode == 0 else {
            let err = Self.extractError(stdout: pushRes.stdout, stderr: pushRes.stderr)
            throw ScreenshotTransferError.pushFailed(err)
        }
        return remotePath
    }

    // MARK: - Helpers

    private func resolveMediaContentURI(serial: String, remotePath: String) async throws -> String {
        let scanCallRes = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: [
                "-s", serial, "shell",
                "content call --uri content://media --method scan_file --arg \(Self.shellQuote(remotePath))"
            ],
            timeout: 10
        )
        if let uri = Self.parseMediaContentURI(from: scanCallRes.stdout) {
            return uri
        }

        _ = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: [
                "-s", serial, "shell",
                "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d \(Self.shellQuote("file://\(remotePath)"))"
            ],
            timeout: 8
        )

        let whereClause = "_data='\(remotePath.replacingOccurrences(of: "'", with: "''"))'"
        for attempt in 0..<6 {
            let queryRes = await ShellRunner.run(
                executable: tools.adbPath,
                arguments: [
                    "-s", serial, "shell",
                    "content query --uri content://media/external/images/media --projection _id --where \(Self.shellQuote(whereClause))"
                ],
                timeout: 6
            )
            if let uri = Self.parseMediaContentURI(from: queryRes.stdout) {
                return uri
            }
            if attempt < 5 {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }

        throw ScreenshotTransferError.mediaScanFailed("未能获取图片 content:// URI")
    }

    private func sendImageIntent(
        serial: String,
        contentURI: String,
        packageName: String,
        displayID: Int?
    ) async throws {
        if let displayID, displayID > 0 {
            let args = Self.buildSendImageIntentArguments(
                serial: serial,
                contentURI: contentURI,
                packageName: packageName,
                displayID: displayID
            )
            let res = await ShellRunner.run(executable: tools.adbPath, arguments: args, timeout: 10)
            if res.exitCode == 0 && !Self.outputIndicatesIntentFailure(res.stdout + "\n" + res.stderr) {
                return
            }
        }

        let fallbackArgs = Self.buildSendImageIntentArguments(
            serial: serial,
            contentURI: contentURI,
            packageName: packageName,
            displayID: nil
        )
        let res = await ShellRunner.run(executable: tools.adbPath, arguments: fallbackArgs, timeout: 10)
        let combined = res.stdout + "\n" + res.stderr
        if res.exitCode != 0 || Self.outputIndicatesIntentFailure(combined) {
            let err = Self.extractError(stdout: res.stdout, stderr: res.stderr)
            throw ScreenshotTransferError.intentFailed(err)
        }
    }

    // MARK: - Pure Testable Helpers

    public static func buildCaptureArguments(mode: MacScreenshotMode, outputPath: String) -> [String] {
        switch mode {
        case .selection:
            return ["-i", "-x", outputPath]
        case .window:
            return ["-i", "-w", "-x", outputPath]
        case .fullScreen:
            return ["-x", outputPath]
        }
    }

    public static func buildSendImageIntentArguments(
        serial: String,
        contentURI: String,
        packageName: String,
        displayID: Int?
    ) -> [String] {
        var cmdParts: [String] = [
            "am start",
            "--user 0",
            "-a android.intent.action.SEND",
            "-t image/png",
            "--eu android.intent.extra.STREAM \(shellQuote(contentURI))",
            "--grant-read-uri-permission",
            "-p \(shellQuote(packageName))"
        ]
        if let displayID, displayID > 0 {
            cmdParts.append("--display \(displayID)")
        }
        return ["-s", serial, "shell", cmdParts.joined(separator: " ")]
    }

    public static func parseMediaContentURI(from output: String) -> String? {
        let uriPattern = #"content://media/[A-Za-z0-9_./-]+"#
        if let regex = try? NSRegularExpression(pattern: uriPattern) {
            let nsRange = NSRange(output.startIndex..., in: output)
            if let match = regex.firstMatch(in: output, range: nsRange),
               let range = Range(match.range, in: output) {
                return String(output[range])
            }
        }

        let idPattern = #"_id=(\d+)"#
        if let regex = try? NSRegularExpression(pattern: idPattern) {
            let nsRange = NSRange(output.startIndex..., in: output)
            if let match = regex.firstMatch(in: output, range: nsRange),
               match.numberOfRanges >= 2,
               let range = Range(match.range(at: 1), in: output) {
                return "content://media/external/images/media/\(output[range])"
            }
        }

        return nil
    }

    public static func outputIndicatesIntentFailure(_ output: String) -> Bool {
        let lower = output.lowercased()
        return lower.contains("error:") || lower.contains("exception") || lower.contains("unable to resolve intent")
    }

    private static func timestampString(from date: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd_HHmmss"
        return fmt.string(from: date)
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func extractError(stdout: String, stderr: String) -> String {
        let err = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !err.isEmpty { return err }
        return stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
