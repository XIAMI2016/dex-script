import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public final class PhoneThumbnailService: Sendable {
    public let tools: DexToolPaths
    public let cacheDirectory: URL
    public let maxFileBytes: Int64
    public let maxCacheBytes: Int64
    public let maxPixelSize: Int

    public init(
        tools: DexToolPaths,
        cacheDirectory: URL? = nil,
        maxFileBytes: Int64 = 25 * 1024 * 1024,
        maxCacheBytes: Int64 = 30 * 1024 * 1024,
        maxPixelSize: Int = 80
    ) {
        self.tools = tools
        self.cacheDirectory = cacheDirectory ?? tools.thumbnailCacheDir
        self.maxFileBytes = maxFileBytes
        self.maxCacheBytes = maxCacheBytes
        self.maxPixelSize = maxPixelSize
    }

    public static func cacheKey(serial: String, item: PhoneFileItem) -> String {
        let mtime = Int64(item.modifiedDate?.timeIntervalSince1970 ?? 0)
        let raw = "\(serial)|\(item.path)|\(item.sizeBytes)|\(mtime)"
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public func cachedThumbnailURL(serial: String, item: PhoneFileItem) -> URL {
        cacheDirectory.appendingPathComponent("\(Self.cacheKey(serial: serial, item: item)).jpg")
    }

    public func fetchThumbnailData(serial: String, item: PhoneFileItem) async -> Data? {
        guard item.isImageFile, item.sizeBytes <= maxFileBytes else { return nil }
        guard !Task.isCancelled else { return nil }

        let fm = FileManager.default
        let cachedURL = cachedThumbnailURL(serial: serial, item: item)
        if let existing = try? Data(contentsOf: cachedURL), !existing.isEmpty {
            // Touch modification date for LRU ordering
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: cachedURL.path)
            return existing
        }

        let tempFile = fm.temporaryDirectory
            .appendingPathComponent("dexbar-thumb-\(UUID().uuidString).\(item.fileExtension.isEmpty ? "img" : item.fileExtension)")
        defer { try? fm.removeItem(at: tempFile) }

        let res = await ShellRunner.runStreaming(
            executable: tools.adbPath,
            arguments: ["-s", serial, "pull", item.path, tempFile.path],
            usePTY: false
        ) { _ in }

        guard !Task.isCancelled, res.exitCode == 0 else { return nil }

        guard let thumbData = Self.makeThumbnailJPEGData(from: tempFile, maxPixelSize: maxPixelSize) else {
            return nil
        }

        try? fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? thumbData.write(to: cachedURL, options: .atomic)
        Self.pruneDiskCacheIfNeeded(in: cacheDirectory, maxBytes: maxCacheBytes)

        return thumbData
    }

    public func clearDiskCache() {
        try? FileManager.default.removeItem(at: cacheDirectory)
    }

    public static func makeThumbnailJPEGData(from imageURL: URL, maxPixelSize: Int = 80) -> Data? {
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(16, maxPixelSize),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let outData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            outData as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.75
        ]
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return outData as Data
    }

    public static func pruneDiskCacheIfNeeded(in directory: URL, maxBytes: Int64) {
        guard maxBytes > 0 else { return }
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        var entries: [(url: URL, size: Int64, mtime: Date)] = []
        var totalBytes: Int64 = 0
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let fileSize = values.fileSize else {
                continue
            }
            let size = Int64(fileSize)
            totalBytes += size
            entries.append((url: url, size: size, mtime: values.contentModificationDate ?? .distantPast))
        }

        guard totalBytes > maxBytes else { return }
        let targetBytes = Int64(Double(maxBytes) * 0.8)
        entries.sort { $0.mtime < $1.mtime }

        for entry in entries {
            guard totalBytes > targetBytes else { break }
            try? fm.removeItem(at: entry.url)
            totalBytes -= entry.size
        }
    }
}
