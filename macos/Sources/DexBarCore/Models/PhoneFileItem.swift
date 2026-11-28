import Foundation

public struct PhoneFileItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let path: String
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let sizeBytes: Int64
    public let modifiedDate: Date?
    public let permissions: String

    public init(
        name: String,
        path: String,
        isDirectory: Bool,
        isSymlink: Bool = false,
        sizeBytes: Int64 = 0,
        modifiedDate: Date? = nil,
        permissions: String = ""
    ) {
        self.id = path
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.isSymlink = isSymlink
        self.sizeBytes = sizeBytes
        self.modifiedDate = modifiedDate
        self.permissions = permissions
    }

    public var fileExtension: String {
        guard !isDirectory else { return "" }
        return URL(fileURLWithPath: name).pathExtension.lowercased()
    }

    public var isApk: Bool {
        !isDirectory && fileExtension == "apk"
    }

    public var isImageFile: Bool {
        guard !isDirectory else { return false }
        return Self.imageExtensions.contains(fileExtension)
    }

    public var isMediaFile: Bool {
        guard !isDirectory else { return false }
        return Self.mediaExtensions.contains(fileExtension)
    }

    public var formattedSize: String {
        if isDirectory { return "--" }
        return Self.formatBytes(sizeBytes)
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }

    public static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "heic", "heif", "gif", "bmp"
    ]

    public static let mediaExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "heic", "heif", "gif", "bmp", "dng",
        "mp4", "mov", "mkv", "webm", "avi", "3gp", "m4v",
        "mp3", "flac", "wav", "m4a", "aac", "ogg", "opus"
    ]
}

public struct PhoneShortcutFolder: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let title: String
    public let path: String
    public let systemImage: String
    public let isCustom: Bool

    public init(title: String, path: String, systemImage: String, isCustom: Bool = false) {
        self.id = path
        self.title = title
        self.path = path
        self.systemImage = systemImage
        self.isCustom = isCustom
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let path = try c.decode(String.self, forKey: .path)
        self.id = path
        self.path = path
        self.title = try c.decode(String.self, forKey: .title)
        self.systemImage = try c.decodeIfPresent(String.self, forKey: .systemImage) ?? "folder"
        self.isCustom = try c.decodeIfPresent(Bool.self, forKey: .isCustom) ?? true
    }

    public static let standardFolders: [PhoneShortcutFolder] = [
        PhoneShortcutFolder(title: "下载", path: "/sdcard/Download", systemImage: "arrow.down.circle"),
        PhoneShortcutFolder(title: "相册", path: "/sdcard/DCIM/Camera", systemImage: "photo.on.rectangle"),
        PhoneShortcutFolder(title: "内部存储", path: "/sdcard", systemImage: "internaldrive")
    ]
}

public struct PhoneStorageInfo: Equatable, Sendable {
    public let totalBytes: Int64
    public let usedBytes: Int64
    public let availableBytes: Int64

    public init(totalBytes: Int64, usedBytes: Int64, availableBytes: Int64) {
        self.totalBytes = max(0, totalBytes)
        self.usedBytes = max(0, usedBytes)
        self.availableBytes = max(0, availableBytes)
    }

    public var usageRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }
}

public enum TransferDirection: String, Sendable {
    case upload
    case download
}

public enum TransferStatus: Equatable, Sendable {
    case queued
    case running(progress: Double?, detail: String?)
    case completed
    case failed(String)
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled:
            return true
        case .queued, .running:
            return false
        }
    }

    public var isActive: Bool {
        switch self {
        case .queued, .running:
            return true
        case .completed, .failed, .cancelled:
            return false
        }
    }
}

public struct FileTransferTask: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let direction: TransferDirection
    public let fileName: String
    public let localURL: URL
    public let remotePath: String
    public let isDirectory: Bool
    public let totalBytes: Int64
    public var status: TransferStatus
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        direction: TransferDirection,
        fileName: String,
        localURL: URL,
        remotePath: String,
        isDirectory: Bool = false,
        totalBytes: Int64 = 0,
        status: TransferStatus = .queued,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.direction = direction
        self.fileName = fileName
        self.localURL = localURL
        self.remotePath = remotePath
        self.isDirectory = isDirectory
        self.totalBytes = totalBytes
        self.status = status
        self.createdAt = createdAt
    }
}
