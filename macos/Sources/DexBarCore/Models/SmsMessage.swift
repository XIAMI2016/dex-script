import Foundation

public struct SmsMessage: Equatable, Identifiable, Sendable {
    public let id: Int64
    public let sender: String
    public let body: String
    public let timestampMs: Int64
    public let smsPackageName: String

    public init(
        id: Int64,
        sender: String,
        body: String,
        timestampMs: Int64,
        smsPackageName: String
    ) {
        self.id = id
        self.sender = sender
        self.body = body
        self.timestampMs = timestampMs
        self.smsPackageName = smsPackageName
    }

    public var notificationTitle: String {
        let trimmed = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "新短信" : "短信 · \(trimmed)"
    }

    public var notificationBody: String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "收到一条新短信，点击查看" : trimmed
    }
}

public enum SmsNotificationParser {
    public static let defaultFallbackSmsPackage = "com.samsung.android.messaging"

    public static let knownSmsPackages: Set<String> = [
        "com.samsung.android.messaging",
        "com.google.android.apps.messaging",
        "com.android.mms",
        "com.miui.mms",
        "com.oneplus.mms",
        "com.huawei.messaging",
        "com.coloros.mms",
        "com.vivo.message"
    ]

    /// Extracts the package name from an Android `logcat -b events` `notification_enqueue` line.
    /// Format: `12-14 10:53:40.171 29055 29055 I notification_enqueue: [uid,pid,pkg,id,tag,userId,...]`
    public static func parseNotificationEnqueuePackage(line: String) -> String? {
        guard line.contains("notification_enqueue"),
              let openBracket = line.firstIndex(of: "[") else {
            return nil
        }
        let rest = line[line.index(after: openBracket)...]
        let fields = rest.split(separator: ",", maxSplits: 4, omittingEmptySubsequences: false)
        guard fields.count >= 3 else { return nil }
        let pkg = fields[2].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pkg.isEmpty, pkg.contains(".") else { return nil }
        return pkg
    }

    public static func isSmsPackage(_ packageName: String, defaultSmsPackage: String?) -> Bool {
        if let defaultSmsPackage, !defaultSmsPackage.isEmpty, packageName == defaultSmsPackage {
            return true
        }
        return knownSmsPackages.contains(packageName)
    }

    /// Parses the default SMS package name from `cmd role get-role-holders android.app.role.SMS`
    /// and fallback `settings get secure sms_default_application`.
    public static func parseDefaultSmsPackage(roleOutput: String, secureSettingOutput: String) -> String? {
        for candidate in [roleOutput, secureSettingOutput] {
            for rawLine in candidate.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if line.isEmpty || line == "null" || line.contains(" ") || line.contains(":") {
                    continue
                }
                if line.contains(".") {
                    return line
                }
            }
        }
        return nil
    }

    /// Parses the latest SMS `_id` from `content query --uri content://sms/inbox --projection _id --sort '_id DESC'`.
    public static func parseLatestSmsId(_ output: String) -> Int64? {
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let range = line.range(of: "_id=") else { continue }
            let afterId = line[range.upperBound...]
            let digits = afterId.prefix { $0.isNumber }
            if let id = Int64(digits) {
                return id
            }
        }
        return nil
    }

    /// Parses rows returned by:
    /// `content query --uri content://sms/inbox --projection _id:address:date:body --where '_id > X' --sort '_id ASC'`
    /// Because `body` is projected last, multi-line bodies and bodies containing `, ` or `=` are preserved intact.
    public static func parseContentQueryOutput(_ output: String, smsPackageName: String) -> [SmsMessage] {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("No result found") else {
            return []
        }

        // Split into individual row blocks starting with "Row: <digits> _id="
        var rowBlocks: [String] = []
        var currentBlock: String?

        for rawLine in output.components(separatedBy: .newlines) {
            if isRowHeaderLine(rawLine) {
                if let block = currentBlock {
                    rowBlocks.append(block)
                }
                currentBlock = rawLine
            } else if let block = currentBlock {
                currentBlock = block + "\n" + rawLine
            }
        }
        if let block = currentBlock {
            rowBlocks.append(block)
        }

        return rowBlocks.compactMap { parseSingleRowBlock($0, smsPackageName: smsPackageName) }
    }

    private static func isRowHeaderLine(_ line: String) -> Bool {
        guard line.hasPrefix("Row: ") else { return false }
        let afterPrefix = line.dropFirst(5)
        let digits = afterPrefix.prefix { $0.isNumber }
        guard !digits.isEmpty else { return false }
        let remainder = afterPrefix.dropFirst(digits.count)
        return remainder.hasPrefix(" _id=")
    }

    private static func parseSingleRowBlock(_ block: String, smsPackageName: String) -> SmsMessage? {
        guard let idRange = block.range(of: "_id="),
              let addressRange = block.range(of: ", address=", range: idRange.upperBound..<block.endIndex),
              let dateRange = block.range(of: ", date=", range: addressRange.upperBound..<block.endIndex),
              let bodyRange = block.range(of: ", body=", range: dateRange.upperBound..<block.endIndex) else {
            return nil
        }

        let idStr = block[idRange.upperBound..<addressRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = Int64(idStr) else { return nil }

        let sender = String(block[addressRange.upperBound..<dateRange.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let dateStr = block[dateRange.upperBound..<bodyRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let timestampMs = Int64(dateStr) ?? 0

        let rawBody = String(block[bodyRange.upperBound...])
        let body = rawBody.trimmingCharacters(in: .newlines)

        return SmsMessage(
            id: id,
            sender: sender,
            body: body,
            timestampMs: timestampMs,
            smsPackageName: smsPackageName
        )
    }
}
