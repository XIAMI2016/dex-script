import AppKit
import Foundation

public actor ApkIconExtractor {
    private let tools: DexToolPaths
    private let maxConcurrent = 2
    private var activeCount = 0
    private var inFlight: Set<String> = []
    private var failedPackages: Set<String> = []

    public init(tools: DexToolPaths) {
        self.tools = tools
        try? FileManager.default.createDirectory(
            at: tools.iconCacheDir,
            withIntermediateDirectories: true
        )
    }

    public func cachedIconPath(for packageName: String) -> URL {
        tools.iconCacheDir.appendingPathComponent("\(packageName).png")
    }

    public func hasCachedIcon(for packageName: String) -> Bool {
        FileManager.default.fileExists(atPath: cachedIconPath(for: packageName).path)
    }

    /// Extracts and caches an app's icon from its APK on the phone.
    /// Returns the cached PNG URL on success, or nil if slow/timed out/failed (UI keeps default placeholder).
    public func extractIconIfNeeded(
        serial: String,
        packageName: String,
        transport: DeviceTransport
    ) async -> URL? {
        let dest = cachedIconPath(for: packageName)
        if FileManager.default.fileExists(atPath: dest.path) {
            return dest
        }
        if failedPackages.contains(packageName) || inFlight.contains(packageName) {
            return nil
        }

        // Respect concurrency cap so we don't clog USB/Wi-Fi
        while activeCount >= maxConcurrent {
            try? await Task.sleep(nanoseconds: 150_000_000)
            if Task.isCancelled { return nil }
        }

        inFlight.insert(packageName)
        activeCount += 1
        defer {
            inFlight.remove(packageName)
            activeCount -= 1
        }

        // 1. Locate base.apk on device
        let pathRes = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "shell", "pm", "path", packageName],
            timeout: 4
        )
        guard pathRes.exitCode == 0,
              let apkRemotePath = Self.parseBaseApkPath(pathRes.stdout) else {
            failedPackages.insert(packageName)
            return nil
        }

        // 2. Pull APK to temporary folder with timeout (slow APKs stay on placeholder icon)
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dex-icon-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let localApk = tmpDir.appendingPathComponent("base.apk")
        let pullTimeout: TimeInterval = transport == .usb ? 15.0 : 6.0
        let pullRes = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "pull", apkRemotePath, localApk.path],
            timeout: pullTimeout
        )
        guard pullRes.exitCode == 0, !pullRes.timedOut,
              FileManager.default.fileExists(atPath: localApk.path) else {
            failedPackages.insert(packageName)
            return nil
        }

        // 3. Primary strategy: binary AndroidManifest.xml + resources.arsc (works on shortened/obfuscated APKs)
        if let pngData = await extractIconViaBinaryManifest(apkPath: localApk.path) {
            try? pngData.write(to: dest, options: .atomic)
            return dest
        }

        // 4. Fallback strategy: filename heuristic in ZIP entries
        let listRes = await ShellRunner.run(
            executable: "/usr/bin/unzip",
            arguments: ["-Z1", localApk.path],
            timeout: 5
        )
        if listRes.exitCode == 0 {
            let entries = listRes.stdout.components(separatedBy: .newlines)
            let candidates = Self.rankIconEntries(entries)
            for entry in candidates.prefix(5) {
                guard let imgData = await ShellRunner.runData(
                    executable: "/usr/bin/unzip",
                    arguments: ["-p", localApk.path, entry],
                    timeout: 4
                ) else { continue }
                if let pngData = Self.renderNormalizedPNG(from: imgData, size: 128) {
                    try? pngData.write(to: dest, options: .atomic)
                    return dest
                }
            }
        }

        failedPackages.insert(packageName)
        return nil
    }

    // MARK: - Binary Manifest + ARSC Icon Extraction

    private func extractIconViaBinaryManifest(apkPath: String) async -> Data? {
        guard let manifestData = await ShellRunner.runData(
            executable: "/usr/bin/unzip",
            arguments: ["-p", apkPath, "AndroidManifest.xml"],
            timeout: 5
        ) else { return nil }

        let iconIds = AndroidBinaryResourceParser.parseManifestIconIds(from: manifestData)
        guard !iconIds.isEmpty else { return nil }

        guard let arscData = await ShellRunner.runData(
            executable: "/usr/bin/unzip",
            arguments: ["-p", apkPath, "resources.arsc"],
            timeout: 6
        ) else { return nil }

        for iconId in iconIds {
            if let png = await resolveIconResource(resourceId: iconId, apkPath: apkPath, arscData: arscData, depth: 0) {
                return png
            }
        }
        return nil
    }

    private func resolveIconResource(
        resourceId: UInt32,
        apkPath: String,
        arscData: Data,
        depth: Int
    ) async -> Data? {
        guard depth < 3 else { return nil }
        let values = AndroidBinaryResourceParser.resolveResourceValues(resourceId: resourceId, in: arscData)

        // First try direct raster image paths (highest density first)
        for val in values {
            if case .filePath(let path) = val {
                let lower = path.lowercased()
                if lower.hasSuffix(".png") || lower.hasSuffix(".webp") {
                    if let imgData = await ShellRunner.runData(
                        executable: "/usr/bin/unzip",
                        arguments: ["-p", apkPath, path],
                        timeout: 4
                    ), let png = Self.renderNormalizedPNG(from: imgData, size: 128) {
                        return png
                    }
                }
            }
        }

        // Next try adaptive-icon XML
        for val in values {
            if case .filePath(let path) = val, path.lowercased().hasSuffix(".xml") {
                guard let xmlData = await ShellRunner.runData(
                    executable: "/usr/bin/unzip",
                    arguments: ["-p", apkPath, path],
                    timeout: 4
                ), let adaptive = AndroidBinaryResourceParser.parseAdaptiveIcon(from: xmlData) else {
                    continue
                }
                if let composed = await composeAdaptiveIcon(adaptive: adaptive, apkPath: apkPath, arscData: arscData) {
                    return composed
                }
            }
        }

        // Finally follow resource aliases
        for val in values {
            if case .reference(let nextId) = val, nextId != resourceId {
                if let png = await resolveIconResource(resourceId: nextId, apkPath: apkPath, arscData: arscData, depth: depth + 1) {
                    return png
                }
            }
        }

        return nil
    }

    private func composeAdaptiveIcon(
        adaptive: AndroidBinaryResourceParser.AdaptiveIconRefs,
        apkPath: String,
        arscData: Data
    ) async -> Data? {
        let fgImage = await loadLayerImage(adaptive.foreground, apkPath: apkPath, arscData: arscData)
        let bgImage = await loadLayerImage(adaptive.background, apkPath: apkPath, arscData: arscData)
        let bgColor = resolveLayerColor(adaptive.background, arscData: arscData)

        guard fgImage != nil || bgImage != nil else { return nil }
        return Self.renderAdaptivePNG(backgroundColor: bgColor, backgroundImage: bgImage, foregroundImage: fgImage, size: 128)
    }

    private func loadLayerImage(
        _ value: AndroidBinaryResourceParser.ResolvedValue?,
        apkPath: String,
        arscData: Data
    ) async -> NSImage? {
        guard let value else { return nil }
        switch value {
        case .filePath(let path):
            let lower = path.lowercased()
            guard lower.hasSuffix(".png") || lower.hasSuffix(".webp") else { return nil }
            guard let data = await ShellRunner.runData(executable: "/usr/bin/unzip", arguments: ["-p", apkPath, path], timeout: 4) else {
                return nil
            }
            return NSImage(data: data)
        case .reference(let refId):
            let candidates = AndroidBinaryResourceParser.resolveResourceValues(resourceId: refId, in: arscData)
            for c in candidates {
                if case .filePath(let path) = c {
                    let lower = path.lowercased()
                    if lower.hasSuffix(".png") || lower.hasSuffix(".webp"),
                       let data = await ShellRunner.runData(executable: "/usr/bin/unzip", arguments: ["-p", apkPath, path], timeout: 4),
                       let img = NSImage(data: data) {
                        return img
                    }
                }
            }
            return nil
        case .color:
            return nil
        }
    }

    private func resolveLayerColor(_ value: AndroidBinaryResourceParser.ResolvedValue?, arscData: Data) -> NSColor? {
        guard let value else { return nil }
        switch value {
        case .color(let argb):
            return Self.nsColor(fromARGB: argb)
        case .reference(let refId):
            let candidates = AndroidBinaryResourceParser.resolveResourceValues(resourceId: refId, in: arscData)
            for c in candidates {
                if case .color(let argb) = c {
                    return Self.nsColor(fromARGB: argb)
                }
            }
            return nil
        case .filePath:
            return nil
        }
    }

    // MARK: - Pure Helpers (unit-testable)

    public static func parseBaseApkPath(_ pmPathOutput: String) -> String? {
        let paths = pmPathOutput
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.hasPrefix("package:") }
            .map { String($0.dropFirst("package:".count)) }

        if let base = paths.first(where: { $0.hasSuffix("/base.apk") }) {
            return base
        }
        return paths.first
    }

    public static func rankIconEntries(_ entries: [String]) -> [String] {
        var scored: [(String, Int)] = []

        for raw in entries {
            let entry = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = entry.lowercased()
            guard lower.hasSuffix(".png") || lower.hasSuffix(".webp") else { continue }
            guard !lower.hasSuffix(".9.png") else { continue }
            guard lower.hasPrefix("res/") || lower.hasPrefix("r/") else { continue }

            let filename = (lower as NSString).lastPathComponent
            var score = 0

            if filename.hasPrefix("ic_launcher_round.") { score += 120 }
            else if filename.hasPrefix("ic_launcher.") { score += 115 }
            else if filename.hasPrefix("app_icon.") || filename.hasPrefix("icon.") { score += 100 }
            else if filename.hasPrefix("ic_launcher_foreground.") { score += 90 }
            else if filename.contains("ic_launcher") && !filename.contains("background") && !filename.contains("monochrome") { score += 85 }
            else if filename.contains("launcher") && !filename.contains("bg") { score += 60 }
            else { continue }

            if lower.contains("xxxhdpi") { score += 50 }
            else if lower.contains("xxhdpi") { score += 40 }
            else if lower.contains("xhdpi") { score += 30 }
            else if lower.contains("hdpi") { score += 20 }
            else if lower.contains("mipmap") { score += 15 }

            if lower.contains("mipmap") { score += 10 }
            if lower.contains("night") { score -= 15 }

            scored.append((entry, score))
        }

        return scored
            .sorted { $0.1 > $1.1 }
            .map { $0.0 }
    }

    private static func nsColor(fromARGB argb: UInt32) -> NSColor {
        let a = CGFloat((argb >> 24) & 0xFF) / 255.0
        let r = CGFloat((argb >> 16) & 0xFF) / 255.0
        let g = CGFloat((argb >> 8) & 0xFF) / 255.0
        let b = CGFloat(argb & 0xFF) / 255.0
        return NSColor(calibratedRed: r, green: g, blue: b, alpha: a == 0 ? 1.0 : a)
    }

    private static func renderNormalizedPNG(from data: Data, size: CGFloat) -> Data? {
        guard let image = NSImage(data: data) else { return nil }
        return renderAdaptivePNG(backgroundColor: nil, backgroundImage: nil, foregroundImage: image, size: size, insetAdaptive: false)
    }

    private static func renderAdaptivePNG(
        backgroundColor: NSColor?,
        backgroundImage: NSImage?,
        foregroundImage: NSImage?,
        size: CGFloat,
        insetAdaptive: Bool = true
    ) -> Data? {
        let targetSize = NSSize(width: size, height: size)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size),
            pixelsHigh: Int(size),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high

        let fullRect = NSRect(origin: .zero, size: targetSize)
        if let bgColor = backgroundColor {
            bgColor.setFill()
            fullRect.fill()
        } else if insetAdaptive && backgroundImage == nil {
            NSColor.white.setFill()
            fullRect.fill()
        }

        // Android adaptive icon layers are 108dp with a 72dp safe viewport (~1.5x zoom crops safe area nicely)
        let drawRect = insetAdaptive ? fullRect.insetBy(dx: -size * 0.22, dy: -size * 0.22) : fullRect

        if let bgImg = backgroundImage {
            bgImg.draw(in: drawRect, from: NSRect(origin: .zero, size: bgImg.size), operation: .sourceOver, fraction: 1.0)
        }
        if let fgImg = foregroundImage {
            fgImg.draw(in: drawRect, from: NSRect(origin: .zero, size: fgImg.size), operation: .sourceOver, fraction: 1.0)
        }

        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
