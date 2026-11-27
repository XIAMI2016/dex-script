import AppKit
import Foundation

public struct CacheStats: Equatable, Sendable {
    public let itemCount: Int
    public let totalBytes: Int64

    public init(itemCount: Int, totalBytes: Int64) {
        self.itemCount = itemCount
        self.totalBytes = totalBytes
    }

    public var formattedSummary: String {
        let mb = Double(totalBytes) / (1024.0 * 1024.0)
        return String(format: "%d 个 · %.1f MB", itemCount, mb)
    }
}

/// Builds lightweight per-app macOS `.app` bundles wrapping the `scrcpy` binary so each launched
/// Android app displays its real icon (with a bottom-right phone badge) and name in the Dock and `Cmd+Tab`.
public enum AppWrapperBuilder {
    /// Bump whenever the rendered Dock icon visual style changes so cached wrappers regenerate automatically.
    public static let iconBadgeVersion = 3

    public struct PreparedWrapper: Sendable {
        public let executableURL: URL
        public let iconDirURL: URL?

        public init(executableURL: URL, iconDirURL: URL?) {
            self.executableURL = executableURL
            self.iconDirURL = iconDirURL
        }
    }

    public static func sanitizedBundleFolderName(for packageName: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let cleaned = packageName.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let result = String(cleaned)
        return result.isEmpty ? "app" : result
    }

    /// Wraps PNG bytes into a valid Apple `.icns` container using `ic08` (256x256 PNG),
    /// optionally compositing a bottom-right phone badge to distinguish mirrored Android apps from native macOS apps.
    public static func buildICNS(fromPNG pngData: Data, addPhoneBadge: Bool = true) -> Data? {
        guard !pngData.isEmpty else { return nil }
        let renderedPNG = renderDockPNG(pngData, size: 256, addPhoneBadge: addPhoneBadge) ?? pngData
        let chunkType = Data("ic08".utf8)
        let chunkLen = UInt32(8 + renderedPNG.count).bigEndian
        let totalLen = UInt32(8 + 8 + renderedPNG.count).bigEndian

        var out = Data()
        out.append(contentsOf: "icns".utf8)
        withUnsafeBytes(of: totalLen) { out.append(contentsOf: $0) }
        out.append(chunkType)
        withUnsafeBytes(of: chunkLen) { out.append(contentsOf: $0) }
        out.append(renderedPNG)
        return out
    }

    /// Renders a 256x256 PNG with optional bottom-right phone badge suitable for both `.icns` and `SCRCPY_ICON_DIR/scrcpy.png`.
    public static func renderDockPNG(_ pngData: Data, size: Int = 256, addPhoneBadge: Bool = true) -> Data? {
        guard let image = NSImage(data: pngData) else { return nil }
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: size,
            pixelsHigh: size,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        let canvas = CGFloat(size)
        NSGraphicsContext.saveGraphicsState()
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return nil
        }
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high

        // Draw base Android app icon with gentle macOS Dock padding + rounded squircle clip
        let inset: CGFloat = canvas * 0.08
        let iconRect = NSRect(x: inset, y: inset, width: canvas - inset * 2, height: canvas - inset * 2)
        let cornerRadius = iconRect.width * 0.225

        ctx.saveGraphicsState()
        NSBezierPath(roundedRect: iconRect, xRadius: cornerRadius, yRadius: cornerRadius).addClip()
        image.draw(in: iconRect, from: NSRect(origin: .zero, size: image.size), operation: .sourceOver, fraction: 1.0)
        ctx.restoreGraphicsState()

        if addPhoneBadge {
            drawPhoneBadge(in: ctx, canvasSize: canvas)
        }

        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    private static func drawPhoneBadge(in ctx: NSGraphicsContext, canvasSize: CGFloat) {
        // AppKit bitmap origin (0, 0) is bottom-left => bottom-right corner has large x, small y
        let badgeDiameter = canvasSize * 0.34
        let margin = canvasSize * 0.04
        let badgeRect = NSRect(
            x: canvasSize - badgeDiameter - margin,
            y: margin,
            width: badgeDiameter,
            height: badgeDiameter
        )

        // Subtle drop shadow so badge cleanly separates from bright or colorful icons
        ctx.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.42)
        shadow.shadowOffset = NSSize(width: 0, height: -3)
        shadow.shadowBlurRadius = 8
        shadow.set()

        let circlePath = NSBezierPath(ovalIn: badgeRect)
        NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.14, alpha: 0.96).setFill()
        circlePath.fill()
        ctx.restoreGraphicsState()

        // Crisp white outer ring border
        let borderWidth = max(3.5, canvasSize * 0.018)
        let ringRect = badgeRect.insetBy(dx: borderWidth / 2, dy: borderWidth / 2)
        let ringPath = NSBezierPath(ovalIn: ringRect)
        ringPath.lineWidth = borderWidth
        NSColor.white.withAlphaComponent(0.95).setStroke()
        ringPath.stroke()

        // Crisp white phone glyph centered inside badge
        let glyphHeight = badgeDiameter * 0.56
        let glyphWidth = glyphHeight * 0.62
        let glyphRect = NSRect(
            x: badgeRect.midX - glyphWidth / 2,
            y: badgeRect.midY - glyphHeight / 2,
            width: glyphWidth,
            height: glyphHeight
        )
        drawVectorPhoneGlyph(in: glyphRect)
    }

    private static func drawVectorPhoneGlyph(in rect: NSRect) {
        let strokeW = max(2.8, rect.width * 0.13)
        let bodyRect = rect.insetBy(dx: strokeW / 2, dy: strokeW / 2)
        let radius = bodyRect.width * 0.24

        // Phone outer frame
        let framePath = NSBezierPath(roundedRect: bodyRect, xRadius: radius, yRadius: radius)
        framePath.lineWidth = strokeW
        NSColor.white.setStroke()
        framePath.stroke()

        // Subtle screen fill tint
        let innerRect = bodyRect.insetBy(dx: strokeW * 0.55, dy: strokeW * 0.55)
        let innerPath = NSBezierPath(roundedRect: innerRect, xRadius: max(2, radius * 0.5), yRadius: max(2, radius * 0.5))
        NSColor.white.withAlphaComponent(0.18).setFill()
        innerPath.fill()

        // Top speaker / dynamic island pill
        let speakerW = bodyRect.width * 0.34
        let speakerH = max(2.2, bodyRect.height * 0.055)
        let speakerRect = NSRect(
            x: bodyRect.midX - speakerW / 2,
            y: bodyRect.maxY - strokeW - speakerH * 1.45,
            width: speakerW,
            height: speakerH
        )
        NSColor.white.setFill()
        NSBezierPath(roundedRect: speakerRect, xRadius: speakerH / 2, yRadius: speakerH / 2).fill()

        // Bottom home indicator bar
        let barW = bodyRect.width * 0.42
        let barH = max(2.2, bodyRect.height * 0.055)
        let barRect = NSRect(
            x: bodyRect.midX - barW / 2,
            y: bodyRect.minY + strokeW + barH * 0.85,
            width: barW,
            height: barH
        )
        NSBezierPath(roundedRect: barRect, xRadius: barH / 2, yRadius: barH / 2).fill()
    }

    /// Ensures a per-app wrapper `.app` exists and returns the executable URL plus optional `SCRCPY_ICON_DIR`.
    public static func prepareWrapper(
        packageName: String,
        displayName: String,
        iconPngURL: URL?,
        scrcpyPath: String,
        wrapperCacheDir: URL
    ) -> PreparedWrapper? {
        let fm = FileManager.default
        let resolvedScrcpy = URL(fileURLWithPath: scrcpyPath).resolvingSymlinksInPath()
        guard fm.isExecutableFile(atPath: resolvedScrcpy.path) else { return nil }

        let folderName = sanitizedBundleFolderName(for: packageName)
        let bundleURL = wrapperCacheDir.appendingPathComponent("\(folderName).app")
        let contentsURL = bundleURL.appendingPathComponent("Contents")
        let macosURL = contentsURL.appendingPathComponent("MacOS")
        let resourcesURL = contentsURL.appendingPathComponent("Resources")
        let execURL = macosURL.appendingPathComponent("scrcpy")
        let plistURL = contentsURL.appendingPathComponent("Info.plist")
        let icnsURL = resourcesURL.appendingPathComponent("AppIcon.icns")
        let scrcpyPngURL = resourcesURL.appendingPathComponent("scrcpy.png")
        let disconnectedPngURL = resourcesURL.appendingPathComponent("disconnected.png")

        do {
            try fm.createDirectory(at: macosURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: resourcesURL, withIntermediateDirectories: true)

            if needsBinaryCopy(source: resolvedScrcpy, destination: execURL) {
                if fm.fileExists(atPath: execURL.path) {
                    try fm.removeItem(at: execURL)
                }
                try fm.copyItem(at: resolvedScrcpy, to: execURL)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)
            }

            let existingBadgeVersion = readBadgeVersion(from: plistURL)
            var hasIcon = fm.fileExists(atPath: icnsURL.path) && fm.fileExists(atPath: scrcpyPngURL.path)
            if let pngURL = iconPngURL, fm.fileExists(atPath: pngURL.path) {
                let needsRegen = existingBadgeVersion != iconBadgeVersion
                    || needsIconUpdate(pngURL: pngURL, icnsURL: icnsURL)
                    || !fm.fileExists(atPath: scrcpyPngURL.path)
                if needsRegen, let pngData = try? Data(contentsOf: pngURL) {
                    if let dockPNG = renderDockPNG(pngData, size: 256, addPhoneBadge: true) {
                        try dockPNG.write(to: scrcpyPngURL, options: .atomic)
                        try? dockPNG.write(to: disconnectedPngURL, options: .atomic)
                        if let icnsData = buildICNS(fromPNG: pngData, addPhoneBadge: true) {
                            try icnsData.write(to: icnsURL, options: .atomic)
                            hasIcon = true
                        }
                    } else if let icnsData = buildICNS(fromPNG: pngData, addPhoneBadge: true) {
                        try icnsData.write(to: icnsURL, options: .atomic)
                        hasIcon = true
                    }
                }
            }

            let safeName = displayName.isEmpty ? packageName : displayName
            var plist: [String: Any] = [
                "CFBundleDevelopmentRegion": "zh_CN",
                "CFBundleDisplayName": safeName,
                "CFBundleName": safeName,
                "CFBundleExecutable": "scrcpy",
                "CFBundleIdentifier": "com.dexbar.app.\(folderName)",
                "CFBundleInfoDictionaryVersion": "6.0",
                "CFBundlePackageType": "APPL",
                "CFBundleShortVersionString": "1.0",
                "CFBundleVersion": "1",
                "DexBarIconBadgeVersion": iconBadgeVersion,
                "LSUIElement": false,
                "NSHighResolutionCapable": true
            ]
            if hasIcon {
                plist["CFBundleIconFile"] = "AppIcon"
            }
            let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try plistData.write(to: plistURL, options: .atomic)

            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: bundleURL.path)
            let iconDir: URL? = fm.fileExists(atPath: scrcpyPngURL.path) ? resourcesURL : nil
            return PreparedWrapper(executableURL: execURL, iconDirURL: iconDir)
        } catch {
            return nil
        }
    }

    public static func prepareWrapperExecutable(
        packageName: String,
        displayName: String,
        iconPngURL: URL?,
        scrcpyPath: String,
        wrapperCacheDir: URL
    ) -> URL? {
        prepareWrapper(
            packageName: packageName,
            displayName: displayName,
            iconPngURL: iconPngURL,
            scrcpyPath: scrcpyPath,
            wrapperCacheDir: wrapperCacheDir
        )?.executableURL
    }

    private static func readBadgeVersion(from plistURL: URL) -> Int {
        guard let data = try? Data(contentsOf: plistURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let ver = dict["DexBarIconBadgeVersion"] as? Int else {
            return 0
        }
        return ver
    }

    private static func needsBinaryCopy(source: URL, destination: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: destination.path),
              let srcAttr = try? fm.attributesOfItem(atPath: source.path),
              let dstAttr = try? fm.attributesOfItem(atPath: destination.path),
              let srcSize = srcAttr[.size] as? NSNumber,
              let dstSize = dstAttr[.size] as? NSNumber else {
            return true
        }
        if srcSize != dstSize { return true }
        if let srcDate = srcAttr[.modificationDate] as? Date,
           let dstDate = dstAttr[.modificationDate] as? Date,
           srcDate > dstDate {
            return true
        }
        return false
    }

    private static func needsIconUpdate(pngURL: URL, icnsURL: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: icnsURL.path),
              let pngAttr = try? fm.attributesOfItem(atPath: pngURL.path),
              let icnsAttr = try? fm.attributesOfItem(atPath: icnsURL.path),
              let pngDate = pngAttr[.modificationDate] as? Date,
              let icnsDate = icnsAttr[.modificationDate] as? Date else {
            return true
        }
        return pngDate > icnsDate
    }

    public static func cacheStats(iconCacheDir: URL, wrapperCacheDir: URL) -> CacheStats {
        let fm = FileManager.default
        var iconCount = 0
        var totalBytes: Int64 = 0

        if let iconItems = try? fm.contentsOfDirectory(at: iconCacheDir, includingPropertiesForKeys: [.fileSizeKey], options: .skipsHiddenFiles) {
            for url in iconItems where url.pathExtension.lowercased() == "png" {
                iconCount += 1
                if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                    totalBytes += Int64(size)
                }
            }
        }

        if let enumerator = fm.enumerator(at: wrapperCacheDir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: .skipsHiddenFiles) {
            for case let fileURL as URL in enumerator {
                if let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                   vals.isRegularFile == true,
                   let size = vals.fileSize {
                    totalBytes += Int64(size)
                }
            }
        }

        return CacheStats(itemCount: iconCount, totalBytes: totalBytes)
    }

    public static func clearCaches(iconCacheDir: URL, wrapperCacheDir: URL) {
        let fm = FileManager.default
        for dir in [iconCacheDir, wrapperCacheDir] {
            if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for item in items {
                    try? fm.removeItem(at: item)
                }
            }
        }
    }
}
