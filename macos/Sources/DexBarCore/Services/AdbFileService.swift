import Foundation

public enum AdbFileError: LocalizedError, Equatable, Sendable {
    case commandFailed(String)
    case cancelled
    case invalidName(String)

    public var errorDescription: String? {
        switch self {
        case .commandFailed(let message):
            return message.isEmpty ? "ADB 文件操作失败" : message
        case .cancelled:
            return "传输已取消"
        case .invalidName(let reason):
            return reason
        }
    }
}

public final class AdbFileService: Sendable {
    public let tools: DexToolPaths

    public init(tools: DexToolPaths) {
        self.tools = tools
    }

    // MARK: - Directory Browsing & Metadata

    public func listDirectory(
        serial: String,
        path: String,
        showHidden: Bool = false
    ) async throws -> [PhoneFileItem] {
        let normalized = Self.normalizeRemotePath(path)
        let listTarget = Self.directoryListingTarget(normalized)
        let quoted = Self.shellQuote(listTarget)
        let cmd = "ls -la --full-time \(quoted) 2>/dev/null || ls -la \(quoted)"
        let res = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "shell", cmd],
            timeout: 12
        )
        let cleanedOut = res.stdout.replacingOccurrences(of: "\r", with: "")
        let cleanedErr = res.stderr.replacingOccurrences(of: "\r", with: "").trimmingCharacters(in: .whitespacesAndNewlines)

        let parsed = Self.parseDirectoryListing(cleanedOut, basePath: normalized, showHidden: showHidden)
        if res.exitCode != 0 && parsed.isEmpty {
            let outFirstLine = cleanedOut
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? ""
            let msg = !cleanedErr.isEmpty
                ? cleanedErr
                : (!outFirstLine.isEmpty ? outFirstLine : "无法读取目录 \(normalized)")
            throw AdbFileError.commandFailed(msg)
        }

        return parsed
    }

    public func fetchStorageInfo(serial: String) async -> PhoneStorageInfo? {
        let res = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "shell", "df -k /sdcard 2>/dev/null"],
            timeout: 6
        )
        guard res.exitCode == 0 else { return nil }
        return Self.parseStorageInfo(res.stdout.replacingOccurrences(of: "\r", with: ""))
    }

    public func existingDirectories(serial: String, paths: [String]) async -> Set<String> {
        guard !paths.isEmpty else { return [] }
        let script = paths.map { path in
            let normalized = Self.normalizeRemotePath(path)
            let q = Self.shellQuote(normalized)
            return "[ -d \(q) ] && printf '%s\\n' \(q)"
        }.joined(separator: "; ")

        let res = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "shell", script],
            timeout: 6
        )
        let lines = res.stdout
            .replacingOccurrences(of: "\r", with: "")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return Set(lines)
    }

    public func ensureRemoteDirectory(serial: String, path: String) async throws {
        let normalized = Self.normalizeRemotePath(path)
        let res = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "shell", "mkdir -p \(Self.shellQuote(normalized))"],
            timeout: 10
        )
        guard res.exitCode == 0 else {
            throw AdbFileError.commandFailed(Self.extractErrorMessage(stdout: res.stdout, stderr: res.stderr))
        }
    }

    public func listFilesRecursively(serial: String, rootPath: String) async throws -> [SyncFileEntry] {
        let normalized = Self.normalizeRemotePath(rootPath)
        let q = Self.shellQuote(normalized)
        // If directory doesn't exist yet, return empty cleanly so first sync can create it.
        let cmd = "if [ ! -d \(q) ]; then echo '__DEXBAR_MISSING__'; else find \(q) -type f -exec stat -c '%Y|%s|%n' {} + 2>/dev/null; fi"
        let res = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "shell", cmd],
            timeout: 30
        )
        if Task.isCancelled {
            throw AdbFileError.cancelled
        }
        let cleaned = res.stdout.replacingOccurrences(of: "\r", with: "")
        if cleaned.trimmingCharacters(in: .whitespacesAndNewlines) == "__DEXBAR_MISSING__" {
            return []
        }
        if res.exitCode != 0 && cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let err = Self.extractErrorMessage(stdout: res.stdout, stderr: res.stderr)
            throw AdbFileError.commandFailed(err)
        }
        return Self.parseRecursiveStatOutput(cleaned, rootPath: normalized)
    }

    // MARK: - Transfer Operations

    private final class ProgressLineBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = ""

        func appendAndParse(_ chunk: String) -> Double? {
            lock.lock()
            defer { lock.unlock() }
            buffer.append(chunk)
            let progress = AdbFileService.parseAdbProgress(buffer)
            if let lastBreak = buffer.lastIndex(where: { $0 == "\r" || $0 == "\n" }) {
                buffer = String(buffer[buffer.index(after: lastBreak)...])
            } else if buffer.count > 256 {
                buffer = String(buffer.suffix(64))
            }
            return progress
        }
    }

    @discardableResult
    public func push(
        serial: String,
        localURL: URL,
        remoteDirectory: String,
        onProgress: @escaping @Sendable (Double?) -> Void
    ) async throws -> String {
        let targetDir = Self.normalizeRemotePath(remoteDirectory)
        let remoteTarget = Self.joinRemotePath(targetDir, localURL.lastPathComponent)
        let lineBuffer = ProgressLineBuffer()

        let res = await ShellRunner.runStreaming(
            executable: tools.adbPath,
            arguments: ["-s", serial, "push", localURL.path, remoteTarget],
            usePTY: true
        ) { chunk in
            if let progress = lineBuffer.appendAndParse(chunk) {
                onProgress(progress)
            }
        }

        if Task.isCancelled || res.exitCode == -2 {
            throw AdbFileError.cancelled
        }
        guard res.exitCode == 0 else {
            let errText = Self.extractErrorMessage(stdout: res.stdout, stderr: res.stderr)
            throw AdbFileError.commandFailed(errText)
        }

        onProgress(1.0)

        let ext = localURL.pathExtension.lowercased()
        if PhoneFileItem.mediaExtensions.contains(ext) {
            await scanMediaFile(serial: serial, remotePath: remoteTarget)
        }

        return remoteTarget
    }

    public func pull(
        serial: String,
        remotePath: String,
        localDestinationURL: URL,
        onProgress: @escaping @Sendable (Double?) -> Void
    ) async throws {
        let normalizedRemote = Self.normalizeRemotePath(remotePath)
        let lineBuffer = ProgressLineBuffer()

        let res = await ShellRunner.runStreaming(
            executable: tools.adbPath,
            arguments: ["-s", serial, "pull", normalizedRemote, localDestinationURL.path],
            usePTY: true
        ) { chunk in
            if let progress = lineBuffer.appendAndParse(chunk) {
                onProgress(progress)
            }
        }

        if Task.isCancelled || res.exitCode == -2 {
            throw AdbFileError.cancelled
        }
        guard res.exitCode == 0 else {
            let errText = Self.extractErrorMessage(stdout: res.stdout, stderr: res.stderr)
            throw AdbFileError.commandFailed(errText)
        }

        onProgress(1.0)
    }

    public func scanMediaFile(serial: String, remotePath: String) async {
        let quoted = Self.shellQuote("file://\(Self.normalizeRemotePath(remotePath))")
        _ = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: [
                "-s", serial, "shell",
                "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d \(quoted) >/dev/null 2>&1"
            ],
            timeout: 5
        )
    }

    // MARK: - File Management

    public func createDirectory(serial: String, parentPath: String, name: String) async throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), trimmed != ".", trimmed != ".." else {
            throw AdbFileError.invalidName("文件夹名称无效，不能包含 / 或为空")
        }
        let target = Self.joinRemotePath(parentPath, trimmed)
        let res = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "shell", "mkdir -p \(Self.shellQuote(target))"],
            timeout: 8
        )
        guard res.exitCode == 0 else {
            throw AdbFileError.commandFailed(Self.extractErrorMessage(stdout: res.stdout, stderr: res.stderr))
        }
        return target
    }

    public func renameItem(serial: String, oldPath: String, newName: String) async throws -> String {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), trimmed != ".", trimmed != ".." else {
            throw AdbFileError.invalidName("名称无效，不能包含 / 或为空")
        }
        let normalizedOld = Self.normalizeRemotePath(oldPath)
        let parent = Self.parentRemotePath(of: normalizedOld)
        let newPath = Self.joinRemotePath(parent, trimmed)
        guard newPath != normalizedOld else { return newPath }

        let res = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "shell", "mv \(Self.shellQuote(normalizedOld)) \(Self.shellQuote(newPath))"],
            timeout: 8
        )
        guard res.exitCode == 0 else {
            throw AdbFileError.commandFailed(Self.extractErrorMessage(stdout: res.stdout, stderr: res.stderr))
        }
        return newPath
    }

    public func deleteItems(serial: String, paths: [String]) async throws {
        let validPaths = paths
            .map { Self.normalizeRemotePath($0) }
            .filter { $0 != "/" && $0 != "/sdcard" && $0 != "/storage/emulated/0" }
        guard !validPaths.isEmpty else {
            throw AdbFileError.invalidName("不允许删除根目录")
        }
        let args = validPaths.map { Self.shellQuote($0) }.joined(separator: " ")
        let res = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "shell", "rm -rf \(args)"],
            timeout: 15
        )
        guard res.exitCode == 0 else {
            throw AdbFileError.commandFailed(Self.extractErrorMessage(stdout: res.stdout, stderr: res.stderr))
        }
    }

    public func installApk(serial: String, localURL: URL) async throws {
        let res = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "install", "-r", localURL.path],
            timeout: 120
        )
        guard res.exitCode == 0 else {
            throw AdbFileError.commandFailed(Self.extractErrorMessage(stdout: res.stdout, stderr: res.stderr))
        }
    }

    // MARK: - Pure Helpers & Parsers (unit-testable)

    public static func shellQuote(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    public static func normalizeRemotePath(_ rawPath: String) -> String {
        var path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty { return "/sdcard" }
        if !path.hasPrefix("/") {
            path = "/" + path
        }
        while path.contains("//") {
            path = path.replacingOccurrences(of: "//", with: "/")
        }
        if path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    public static func directoryListingTarget(_ rawPath: String) -> String {
        let normalized = normalizeRemotePath(rawPath)
        return normalized == "/" ? "/" : normalized + "/"
    }

    public static func joinRemotePath(_ base: String, _ component: String) -> String {
        let normalizedBase = normalizeRemotePath(base)
        let cleanComponent = component.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if cleanComponent.isEmpty { return normalizedBase }
        if normalizedBase == "/" { return "/" + cleanComponent }
        return normalizedBase + "/" + cleanComponent
    }

    public static func parentRemotePath(of path: String) -> String {
        let normalized = normalizeRemotePath(path)
        guard normalized != "/" else { return "/" }
        guard let lastSlash = normalized.lastIndex(of: "/") else { return "/" }
        if lastSlash == normalized.startIndex { return "/" }
        return String(normalized[..<lastSlash])
    }

    public static func parseDirectoryListing(
        _ output: String,
        basePath: String,
        showHidden: Bool = false
    ) -> [PhoneFileItem] {
        let normalizedBase = normalizeRemotePath(basePath)
        var items: [PhoneFileItem] = []

        let fullTimeFormatter = DateFormatter()
        fullTimeFormatter.locale = Locale(identifier: "en_US_POSIX")
        fullTimeFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"

        let shortIsoFormatter = DateFormatter()
        shortIsoFormatter.locale = Locale(identifier: "en_US_POSIX")
        shortIsoFormatter.dateFormat = "yyyy-MM-dd HH:mm"

        let fullTimePattern = #"^([d\-lcbps][rwxstST\-]{9}[.+@]?)\s+\d+\s+\S+\s+\S+\s+(\d+)\s+(\d{4}-\d{2}-\d{2})\s+(\d{2}:\d{2}:\d{2})(?:\.\d+)?\s+([+-]\d{4})\s+(.+)$"#
        let shortIsoPattern = #"^([d\-lcbps][rwxstST\-]{9}[.+@]?)\s+\d+\s+\S+\s+\S+\s+(\d+)\s+(\d{4}-\d{2}-\d{2})\s+(\d{2}:\d{2})\s+(.+)$"#
        let classicPattern = #"^([d\-lcbps][rwxstST\-]{9}[.+@]?)\s+\d+\s+\S+\s+\S+\s+(\d+)\s+([A-Z][a-z]{2}\s+\d{1,2}\s+(?:\d{2}:\d{2}|\d{4}))\s+(.+)$"#

        let fullTimeRegex = try? NSRegularExpression(pattern: fullTimePattern)
        let shortIsoRegex = try? NSRegularExpression(pattern: shortIsoPattern)
        let classicRegex = try? NSRegularExpression(pattern: classicPattern)

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            guard !line.isEmpty, !line.hasPrefix("total ") else { continue }
            let nsLine = line as NSString
            let range = NSRange(location: 0, length: nsLine.length)

            var perms = ""
            var sizeBytes: Int64 = 0
            var modifiedDate: Date?
            var rawName = ""

            if let match = fullTimeRegex?.firstMatch(in: line, range: range) {
                perms = nsLine.substring(with: match.range(at: 1))
                sizeBytes = Int64(nsLine.substring(with: match.range(at: 2))) ?? 0
                let dateStr = "\(nsLine.substring(with: match.range(at: 3))) \(nsLine.substring(with: match.range(at: 4))) \(nsLine.substring(with: match.range(at: 5)))"
                modifiedDate = fullTimeFormatter.date(from: dateStr)
                rawName = nsLine.substring(with: match.range(at: 6))
            } else if let match = shortIsoRegex?.firstMatch(in: line, range: range) {
                perms = nsLine.substring(with: match.range(at: 1))
                sizeBytes = Int64(nsLine.substring(with: match.range(at: 2))) ?? 0
                let dateStr = "\(nsLine.substring(with: match.range(at: 3))) \(nsLine.substring(with: match.range(at: 4)))"
                modifiedDate = shortIsoFormatter.date(from: dateStr)
                rawName = nsLine.substring(with: match.range(at: 5))
            } else if let match = classicRegex?.firstMatch(in: line, range: range) {
                perms = nsLine.substring(with: match.range(at: 1))
                sizeBytes = Int64(nsLine.substring(with: match.range(at: 2))) ?? 0
                rawName = nsLine.substring(with: match.range(at: 4))
            } else {
                continue
            }

            let isSymlink = perms.hasPrefix("l")
            let isDirectory = perms.hasPrefix("d")
            var name = rawName
            if isSymlink, let arrowRange = rawName.range(of: " -> ") {
                name = String(rawName[..<arrowRange.lowerBound])
            }

            guard !name.isEmpty, name != ".", name != ".." else { continue }
            if !showHidden && name.hasPrefix(".") { continue }

            let fullPath = joinRemotePath(normalizedBase, name)
            items.append(PhoneFileItem(
                name: name,
                path: fullPath,
                isDirectory: isDirectory,
                isSymlink: isSymlink,
                sizeBytes: sizeBytes,
                modifiedDate: modifiedDate,
                permissions: perms
            ))
        }

        return items.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    public static func parseRecursiveStatOutput(_ output: String, rootPath: String) -> [SyncFileEntry] {
        let normalizedRoot = normalizeRemotePath(rootPath)
        let prefix = normalizedRoot == "/" ? "/" : normalizedRoot + "/"
        var entries: [SyncFileEntry] = []

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            guard !line.isEmpty else { continue }
            guard let firstBar = line.firstIndex(of: "|") else { continue }
            let afterFirst = line.index(after: firstBar)
            guard afterFirst < line.endIndex,
                  let secondBar = line[afterFirst...].firstIndex(of: "|") else { continue }

            let mtimeStr = String(line[..<firstBar]).trimmingCharacters(in: .whitespaces)
            let sizeStr = String(line[afterFirst..<secondBar]).trimmingCharacters(in: .whitespaces)
            let fullPath = String(line[line.index(after: secondBar)...])

            guard let mtime = Int64(mtimeStr),
                  let size = Int64(sizeStr),
                  fullPath.hasPrefix(prefix) else {
                continue
            }

            let relative = String(fullPath.dropFirst(prefix.count))
            guard !relative.isEmpty, !FolderSyncService.shouldIgnore(relativePath: relative) else {
                continue
            }

            entries.append(SyncFileEntry(
                relativePath: relative,
                sizeBytes: max(0, size),
                modifiedEpoch: mtime
            ))
        }

        return entries.sorted { $0.relativePath < $1.relativePath }
    }

    public static func parseAdbProgress(_ chunk: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: #"\[\s*(\d{1,3})%\]"#) else {
            return nil
        }
        let ns = chunk as NSString
        let matches = regex.matches(in: chunk, range: NSRange(location: 0, length: ns.length))
        guard let last = matches.last,
              let pct = Int(ns.substring(with: last.range(at: 1))) else {
            return nil
        }
        return min(1.0, max(0.0, Double(pct) / 100.0))
    }

    public static func parseStorageInfo(_ output: String) -> PhoneStorageInfo? {
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("Filesystem") else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 4,
                  let totalKB = Int64(parts[1]),
                  let usedKB = Int64(parts[2]),
                  let availKB = Int64(parts[3]),
                  totalKB > 0 else {
                continue
            }
            return PhoneStorageInfo(
                totalBytes: totalKB * 1024,
                usedBytes: usedKB * 1024,
                availableBytes: availKB * 1024
            )
        }
        return nil
    }

    private static func extractErrorMessage(stdout: String, stderr: String) -> String {
        let combined = [stderr, stdout]
            .map { $0.replacingOccurrences(of: "\r", with: "").trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        if combined.isEmpty { return "ADB 命令执行失败" }
        let lines = combined.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return lines.last ?? combined
    }
}
