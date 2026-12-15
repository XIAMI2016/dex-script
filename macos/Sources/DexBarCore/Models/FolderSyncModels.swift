import Foundation

public enum AutoSyncRule: String, Codable, CaseIterable, Identifiable, Sendable {
    case macToPhone = "mac_to_phone"
    case phoneToMac = "phone_to_mac"
    case bidirectionalNewest = "bidirectional_newest"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .macToPhone: return "Mac → 手机"
        case .phoneToMac: return "手机 → Mac"
        case .bidirectionalNewest: return "双向合并"
        }
    }

    public var descriptionText: String {
        switch self {
        case .macToPhone:
            return "以 Mac 为准，将 Mac 新增或更新的文件推送到手机（不删手机已有文件）"
        case .phoneToMac:
            return "以手机为准，将手机新增或更新的文件拉取到 Mac（不删 Mac 已有文件）"
        case .bidirectionalNewest:
            return "两边新增文件互补，同名差异文件保留修改时间较新的一端（不删除文件）"
        }
    }

    public var syncDirection: FolderSyncDirection {
        switch self {
        case .macToPhone: return .macToPhone
        case .phoneToMac: return .phoneToMac
        case .bidirectionalNewest: return .bidirectionalNewest
        }
    }
}

public enum FolderSyncDirection: String, Sendable {
    case macToPhone
    case phoneToMac
    case bidirectionalNewest

    public var displayName: String {
        switch self {
        case .macToPhone: return "Mac → 手机"
        case .phoneToMac: return "手机 → Mac"
        case .bidirectionalNewest: return "双向合并"
        }
    }
}

public struct FolderSyncPair: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var macPath: String
    public var phonePath: String
    public var autoSyncEnabled: Bool
    public var autoSyncRule: AutoSyncRule
    public var lastSyncAt: Date?
    public var lastSyncSummary: String?

    public init(
        id: UUID = UUID(),
        name: String,
        macPath: String,
        phonePath: String,
        autoSyncEnabled: Bool = false,
        autoSyncRule: AutoSyncRule = .macToPhone,
        lastSyncAt: Date? = nil,
        lastSyncSummary: String? = nil
    ) {
        self.id = id
        self.name = name
        self.macPath = macPath
        self.phonePath = phonePath
        self.autoSyncEnabled = autoSyncEnabled
        self.autoSyncRule = autoSyncRule
        self.lastSyncAt = lastSyncAt
        self.lastSyncSummary = lastSyncSummary
    }
}

public struct SyncFileEntry: Equatable, Sendable {
    public let relativePath: String
    public let sizeBytes: Int64
    public let modifiedEpoch: Int64

    public init(relativePath: String, sizeBytes: Int64, modifiedEpoch: Int64) {
        self.relativePath = relativePath
        self.sizeBytes = sizeBytes
        self.modifiedEpoch = modifiedEpoch
    }
}

public struct SyncBaselineEntry: Codable, Equatable, Sendable {
    public let sizeBytes: Int64
    public let macModifiedEpoch: Int64
    public let phoneModifiedEpoch: Int64

    public init(sizeBytes: Int64, macModifiedEpoch: Int64, phoneModifiedEpoch: Int64) {
        self.sizeBytes = sizeBytes
        self.macModifiedEpoch = macModifiedEpoch
        self.phoneModifiedEpoch = phoneModifiedEpoch
    }
}

public struct FolderSyncBaseline: Codable, Equatable, Sendable {
    public var entries: [String: SyncBaselineEntry]

    public init(entries: [String: SyncBaselineEntry] = [:]) {
        self.entries = entries
    }
}

public enum SyncPlanAction: Equatable, Sendable {
    case upload(
        relativePath: String,
        localURL: URL,
        remotePath: String,
        sizeBytes: Int64,
        overwritesExisting: Bool,
        existingPhoneModifiedEpoch: Int64?
    )
    case download(
        relativePath: String,
        remotePath: String,
        localURL: URL,
        sizeBytes: Int64,
        remoteModifiedEpoch: Int64,
        overwritesExisting: Bool,
        existingMacModifiedEpoch: Int64?
    )

    public var relativePath: String {
        switch self {
        case .upload(let path, _, _, _, _, _): return path
        case .download(let path, _, _, _, _, _, _): return path
        }
    }
}

public enum SyncRollbackTarget: String, Codable, Sendable {
    case mac
    case phone

    public var displayName: String {
        switch self {
        case .mac: return "Mac"
        case .phone: return "手机"
        }
    }
}

public struct SyncRollbackFileRecord: Codable, Equatable, Sendable {
    public let relativePath: String
    public let backupRelativePath: String
    public let originalModifiedEpoch: Int64?

    public init(
        relativePath: String,
        backupRelativePath: String,
        originalModifiedEpoch: Int64?
    ) {
        self.relativePath = relativePath
        self.backupRelativePath = backupRelativePath
        self.originalModifiedEpoch = originalModifiedEpoch
    }
}

public struct SyncRollbackSnapshot: Codable, Equatable, Sendable {
    public let target: SyncRollbackTarget
    public let createdAt: Date
    public let overwrittenFiles: [SyncRollbackFileRecord]
    public let addedRelativePaths: [String]

    public init(
        target: SyncRollbackTarget,
        createdAt: Date = Date(),
        overwrittenFiles: [SyncRollbackFileRecord],
        addedRelativePaths: [String]
    ) {
        self.target = target
        self.createdAt = createdAt
        self.overwrittenFiles = overwrittenFiles
        self.addedRelativePaths = addedRelativePaths
    }

    public var totalAffectedCount: Int {
        overwrittenFiles.count + addedRelativePaths.count
    }

    public var isEmpty: Bool {
        overwrittenFiles.isEmpty && addedRelativePaths.isEmpty
    }

    public var shortSummary: String {
        var parts: [String] = []
        if !overwrittenFiles.isEmpty {
            parts.append("\(overwrittenFiles.count) 覆盖")
        }
        if !addedRelativePaths.isEmpty {
            parts.append("\(addedRelativePaths.count) 新增")
        }
        return parts.isEmpty ? "无变更" : parts.joined(separator: " / ")
    }
}

public struct FolderSyncRollbackRecord: Codable, Equatable, Sendable {
    public var mac: SyncRollbackSnapshot?
    public var phone: SyncRollbackSnapshot?

    public init(mac: SyncRollbackSnapshot? = nil, phone: SyncRollbackSnapshot? = nil) {
        self.mac = mac
        self.phone = phone
    }
}

public struct FolderSyncProgress: Equatable, Sendable {
    public let pairID: UUID
    public let phase: String
    public let currentFileName: String?
    public let completedItems: Int
    public let totalItems: Int
    public let fraction: Double?

    public init(
        pairID: UUID,
        phase: String,
        currentFileName: String? = nil,
        completedItems: Int = 0,
        totalItems: Int = 0,
        fraction: Double? = nil
    ) {
        self.pairID = pairID
        self.phase = phase
        self.currentFileName = currentFileName
        self.completedItems = completedItems
        self.totalItems = totalItems
        self.fraction = fraction
    }
}

public struct FolderSyncResult: Equatable, Sendable {
    public let uploadedCount: Int
    public let downloadedCount: Int
    public let skippedCount: Int
    public let failedFiles: [String]

    public init(
        uploadedCount: Int,
        downloadedCount: Int,
        skippedCount: Int,
        failedFiles: [String] = []
    ) {
        self.uploadedCount = uploadedCount
        self.downloadedCount = downloadedCount
        self.skippedCount = skippedCount
        self.failedFiles = failedFiles
    }

    public var transferredCount: Int {
        uploadedCount + downloadedCount
    }

    public var summaryText: String {
        if transferredCount == 0 && failedFiles.isEmpty {
            return skippedCount > 0 ? "已是最新（跳过 \(skippedCount) 个文件）" : "目录为空，无需同步"
        }
        var parts: [String] = []
        if uploadedCount > 0 { parts.append("上传 \(uploadedCount) 个") }
        if downloadedCount > 0 { parts.append("下载 \(downloadedCount) 个") }
        if skippedCount > 0 { parts.append("跳过 \(skippedCount) 个") }
        if !failedFiles.isEmpty { parts.append("失败 \(failedFiles.count) 个") }
        return parts.joined(separator: "，")
    }
}
