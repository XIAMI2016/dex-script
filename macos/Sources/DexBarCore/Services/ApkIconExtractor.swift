import AppKit
import CoreGraphics
import Foundation

public actor ApkIconExtractor {
    public struct ExtractionResult: Sendable {
        public let iconURL: URL?
        public let label: String?
    }

    private let tools: DexToolPaths
    private let maxConcurrent = 2
    private var activeCount = 0
    private var inFlight: Set<String> = []
    private var failedPackages: Set<String> = []
    private var cachedLabels: [String: String] = [:]

    private var labelsCacheFile: URL {
        tools.iconCacheDir.deletingLastPathComponent().appendingPathComponent("app-labels.json")
    }

    public init(tools: DexToolPaths) {
        self.tools = tools
        try? FileManager.default.createDirectory(
            at: tools.iconCacheDir,
            withIntermediateDirectories: true
        )
        let file = tools.iconCacheDir.deletingLastPathComponent().appendingPathComponent("app-labels.json")
        if let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            self.cachedLabels = decoded
        }
    }

    public func cachedIconPath(for packageName: String) -> URL {
        tools.iconCacheDir.appendingPathComponent("\(packageName).png")
    }

    public func hasCachedIcon(for packageName: String) -> Bool {
        FileManager.default.fileExists(atPath: cachedIconPath(for: packageName).path)
    }

    public func cachedAppLabels() -> [String: String] {
        cachedLabels
    }

    private func storeLabel(_ label: String?, for packageName: String) {
        guard let label else { return }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, cachedLabels[packageName] != trimmed else { return }
        cachedLabels[packageName] = trimmed
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(cachedLabels) {
            try? data.write(to: labelsCacheFile, options: .atomic)
        }
    }

    /// Extracts and caches an app's icon from its APK on the phone.
    /// Returns the cached PNG URL on success, or nil if slow/timed out/failed (UI keeps default placeholder).
    public func extractIconIfNeeded(
        serial: String,
        packageName: String,
        transport: DeviceTransport
    ) async -> URL? {
        let res = await extractIconAndLabelIfNeeded(
            serial: serial,
            packageName: packageName,
            transport: transport,
            needLabel: false
        )
        return res.iconURL
    }

    /// Extracts and caches an app's icon (and optionally its real `android:label`) from its APK(s).
    public func extractIconAndLabelIfNeeded(
        serial: String,
        packageName: String,
        transport: DeviceTransport,
        needLabel: Bool
    ) async -> ExtractionResult {
        let dest = cachedIconPath(for: packageName)
        let hasIcon = FileManager.default.fileExists(atPath: dest.path)
        let existingLabel = cachedLabels[packageName]

        if hasIcon && (!needLabel || existingLabel != nil) {
            return ExtractionResult(iconURL: dest, label: existingLabel)
        }
        if failedPackages.contains(packageName) || inFlight.contains(packageName) {
            return ExtractionResult(iconURL: hasIcon ? dest : nil, label: existingLabel)
        }

        // Respect concurrency cap so we don't clog USB/Wi-Fi
        while activeCount >= maxConcurrent {
            try? await Task.sleep(nanoseconds: 150_000_000)
            if Task.isCancelled {
                return ExtractionResult(iconURL: hasIcon ? dest : nil, label: existingLabel)
            }
        }

        inFlight.insert(packageName)
        activeCount += 1
        defer {
            inFlight.remove(packageName)
            activeCount -= 1
        }

        // 1. Locate base.apk and candidate split APKs on device
        let pathRes = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "shell", "pm", "path", packageName],
            timeout: 4
        )
        guard pathRes.exitCode == 0,
              let apkPaths = Self.parseApkPaths(pathRes.stdout) else {
            failedPackages.insert(packageName)
            return ExtractionResult(iconURL: hasIcon ? dest : nil, label: existingLabel)
        }

        // 2. Pull base.apk to temporary folder with generous USB timeout for large APKs (e.g. 200-600 MB)
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dex-icon-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let localBaseApk = tmpDir.appendingPathComponent("base.apk")
        let pullTimeout: TimeInterval = transport == .usb ? 45.0 : 8.0
        let pullRes = await ShellRunner.run(
            executable: tools.adbPath,
            arguments: ["-s", serial, "pull", apkPaths.base, localBaseApk.path],
            timeout: pullTimeout
        )
        guard pullRes.exitCode == 0, !pullRes.timedOut,
              FileManager.default.fileExists(atPath: localBaseApk.path) else {
            if !pullRes.timedOut {
                failedPackages.insert(packageName)
            }
            return ExtractionResult(iconURL: hasIcon ? dest : nil, label: existingLabel)
        }

        var localApkPaths: [String] = [localBaseApk.path]
        var remainingRemoteSplits = apkPaths.splits

        // Helper to lazily pull the next density/resource split APK only when base.apk lacks the entry
        func pullNextSplitIfAvailable() async -> String? {
            guard !remainingRemoteSplits.isEmpty else { return nil }
            let remote = remainingRemoteSplits.removeFirst()
            let splitFile = tmpDir.appendingPathComponent("split_\(localApkPaths.count).apk")
            let res = await ShellRunner.run(
                executable: tools.adbPath,
                arguments: ["-s", serial, "pull", remote, splitFile.path],
                timeout: transport == .usb ? 15.0 : 6.0
            )
            guard res.exitCode == 0, !res.timedOut,
                  FileManager.default.fileExists(atPath: splitFile.path) else {
                return nil
            }
            localApkPaths.append(splitFile.path)
            return splitFile.path
        }

        // 3. Primary strategy: binary AndroidManifest.xml + resources.arsc
        let manifestData = await ShellRunner.runData(
            executable: "/usr/bin/unzip",
            arguments: ["-p", localBaseApk.path, "AndroidManifest.xml"],
            timeout: 5
        )
        let arscData = await ShellRunner.runData(
            executable: "/usr/bin/unzip",
            arguments: ["-p", localBaseApk.path, "resources.arsc"],
            timeout: 6
        )

        var resolvedLabel = existingLabel
        if let manifestData, (needLabel || existingLabel == nil) {
            if let extractedLabel = AndroidBinaryResourceParser.parseManifestLabel(from: manifestData, arscData: arscData) {
                resolvedLabel = extractedLabel
                storeLabel(extractedLabel, for: packageName)
            }
        }

        if hasIcon {
            return ExtractionResult(iconURL: dest, label: resolvedLabel)
        }

        if let manifestData, let arscData {
            let iconIds = AndroidBinaryResourceParser.parseManifestIconIds(from: manifestData)
            for iconId in iconIds {
                if let png = await resolveIconResource(
                    resourceId: iconId,
                    apkPaths: { localApkPaths },
                    pullNextSplit: pullNextSplitIfAvailable,
                    arscData: arscData,
                    depth: 0
                ) {
                    try? png.write(to: dest, options: .atomic)
                    return ExtractionResult(iconURL: dest, label: resolvedLabel)
                }
            }
        }

        // 4. Fallback strategy: filename heuristic in ZIP entries (base.apk + density splits)
        if localApkPaths.count == 1, !remainingRemoteSplits.isEmpty {
            _ = await pullNextSplitIfAvailable()
        }
        for apkPath in localApkPaths {
            let listRes = await ShellRunner.run(
                executable: "/usr/bin/unzip",
                arguments: ["-Z1", apkPath],
                timeout: 5
            )
            if listRes.exitCode == 0 {
                let entries = listRes.stdout.components(separatedBy: .newlines)
                let candidates = Self.rankIconEntries(entries)
                for entry in candidates.prefix(5) {
                    guard let imgData = await ShellRunner.runData(
                        executable: "/usr/bin/unzip",
                        arguments: ["-p", apkPath, entry],
                        timeout: 4
                    ) else { continue }
                    if let pngData = Self.renderNormalizedPNG(from: imgData, size: 128) {
                        try? pngData.write(to: dest, options: .atomic)
                        return ExtractionResult(iconURL: dest, label: resolvedLabel)
                    }
                }
            }
        }

        failedPackages.insert(packageName)
        return ExtractionResult(iconURL: nil, label: resolvedLabel)
    }

    // MARK: - Binary Manifest + ARSC Icon Extraction

    private func readEntryFromApks(
        _ entryPath: String,
        apkPaths: () -> [String],
        pullNextSplit: () async -> String?
    ) async -> Data? {
        for apk in apkPaths() {
            if let data = await ShellRunner.runData(
                executable: "/usr/bin/unzip",
                arguments: ["-p", apk, entryPath],
                timeout: 4
            ), !data.isEmpty {
                return data
            }
        }
        while let newSplit = await pullNextSplit() {
            if let data = await ShellRunner.runData(
                executable: "/usr/bin/unzip",
                arguments: ["-p", newSplit, entryPath],
                timeout: 4
            ), !data.isEmpty {
                return data
            }
        }
        return nil
    }

    private func resolveIconResource(
        resourceId: UInt32,
        apkPaths: () -> [String],
        pullNextSplit: () async -> String?,
        arscData: Data,
        depth: Int
    ) async -> Data? {
        guard depth < 4 else { return nil }
        let values = AndroidBinaryResourceParser.resolveResourceValues(resourceId: resourceId, in: arscData)

        // First try direct raster image paths (highest density first)
        for val in values {
            if case .filePath(let path) = val {
                let lower = path.lowercased()
                if lower.hasSuffix(".png") || lower.hasSuffix(".webp") {
                    if let imgData = await readEntryFromApks(path, apkPaths: apkPaths, pullNextSplit: pullNextSplit),
                       let png = Self.renderNormalizedPNG(from: imgData, size: 128) {
                        return png
                    }
                }
            }
        }

        // Next try adaptive-icon XML or direct vector XML
        for val in values {
            if case .filePath(let path) = val, path.lowercased().hasSuffix(".xml") {
                guard let xmlData = await readEntryFromApks(path, apkPaths: apkPaths, pullNextSplit: pullNextSplit) else {
                    continue
                }
                if let adaptive = AndroidBinaryResourceParser.parseAdaptiveIcon(from: xmlData) {
                    if let composed = await composeAdaptiveIcon(
                        adaptive: adaptive,
                        apkPaths: apkPaths,
                        pullNextSplit: pullNextSplit,
                        arscData: arscData
                    ) {
                        return composed
                    }
                }
                if let vector = AndroidBinaryResourceParser.parseVectorDrawable(from: xmlData),
                   let img = renderVectorDrawable(vector, arscData: arscData, size: 128),
                   let png = Self.renderAdaptivePNG(
                       backgroundColor: nil,
                       backgroundImage: nil,
                       foregroundImage: img,
                       size: 128,
                       insetAdaptive: false
                   ) {
                    return png
                }
            }
        }

        // Finally follow resource aliases
        for val in values {
            if case .reference(let nextId) = val, nextId != resourceId {
                if let png = await resolveIconResource(
                    resourceId: nextId,
                    apkPaths: apkPaths,
                    pullNextSplit: pullNextSplit,
                    arscData: arscData,
                    depth: depth + 1
                ) {
                    return png
                }
            }
        }

        return nil
    }

    private func composeAdaptiveIcon(
        adaptive: AndroidBinaryResourceParser.AdaptiveIconRefs,
        apkPaths: () -> [String],
        pullNextSplit: () async -> String?,
        arscData: Data
    ) async -> Data? {
        let fgImage = await loadLayerImage(adaptive.foreground, apkPaths: apkPaths, pullNextSplit: pullNextSplit, arscData: arscData, depth: 0)
        let bgImage = await loadLayerImage(adaptive.background, apkPaths: apkPaths, pullNextSplit: pullNextSplit, arscData: arscData, depth: 0)
        let bgColor = resolveLayerColor(adaptive.background, arscData: arscData, depth: 0)

        guard fgImage != nil || bgImage != nil else { return nil }
        return Self.renderAdaptivePNG(backgroundColor: bgColor, backgroundImage: bgImage, foregroundImage: fgImage, size: 128)
    }

    private func loadLayerImage(
        _ value: AndroidBinaryResourceParser.ResolvedValue?,
        apkPaths: () -> [String],
        pullNextSplit: () async -> String?,
        arscData: Data,
        depth: Int
    ) async -> NSImage? {
        guard let value, depth < 3 else { return nil }
        switch value {
        case .filePath(let path):
            let lower = path.lowercased()
            if lower.hasSuffix(".png") || lower.hasSuffix(".webp") {
                guard let data = await readEntryFromApks(path, apkPaths: apkPaths, pullNextSplit: pullNextSplit) else {
                    return nil
                }
                return NSImage(data: data)
            } else if lower.hasSuffix(".xml") {
                guard let xmlData = await readEntryFromApks(path, apkPaths: apkPaths, pullNextSplit: pullNextSplit) else {
                    return nil
                }
                if let vector = AndroidBinaryResourceParser.parseVectorDrawable(from: xmlData) {
                    return renderVectorDrawable(vector, arscData: arscData, size: 192)
                }
            }
            return nil
        case .reference(let refId):
            let candidates = AndroidBinaryResourceParser.resolveResourceValues(resourceId: refId, in: arscData)
            // Prefer raster PNG/WebP first
            for c in candidates {
                if case .filePath(let path) = c {
                    let lower = path.lowercased()
                    if lower.hasSuffix(".png") || lower.hasSuffix(".webp"),
                       let data = await readEntryFromApks(path, apkPaths: apkPaths, pullNextSplit: pullNextSplit),
                       let img = NSImage(data: data) {
                        return img
                    }
                }
            }
            // Fall back to VectorDrawable XML
            for c in candidates {
                if case .filePath(let path) = c, path.lowercased().hasSuffix(".xml"),
                   let xmlData = await readEntryFromApks(path, apkPaths: apkPaths, pullNextSplit: pullNextSplit),
                   let vector = AndroidBinaryResourceParser.parseVectorDrawable(from: xmlData),
                   let img = renderVectorDrawable(vector, arscData: arscData, size: 192) {
                    return img
                }
            }
            // Follow reference aliases
            for c in candidates {
                if case .reference(let nextId) = c, nextId != refId {
                    if let img = await loadLayerImage(.reference(nextId), apkPaths: apkPaths, pullNextSplit: pullNextSplit, arscData: arscData, depth: depth + 1) {
                        return img
                    }
                }
            }
            return nil
        case .color:
            return nil
        }
    }

    private func resolveLayerColor(
        _ value: AndroidBinaryResourceParser.ResolvedValue?,
        arscData: Data,
        depth: Int = 0
    ) -> NSColor? {
        guard let value, depth < 3 else { return nil }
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
            for c in candidates {
                if case .reference(let nextId) = c, nextId != refId,
                   let color = resolveLayerColor(.reference(nextId), arscData: arscData, depth: depth + 1) {
                    return color
                }
            }
            return nil
        case .filePath:
            return nil
        }
    }

    // MARK: - VectorDrawable Rendering

    private func renderVectorDrawable(
        _ vector: AndroidBinaryResourceParser.VectorDrawable,
        arscData: Data,
        size: CGFloat
    ) -> NSImage? {
        let px = Int(size)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let cg = nsCtx.cgContext
        cg.setAllowsAntialiasing(true)
        cg.setShouldAntialias(true)

        // Flip Y so Android VectorDrawable coordinates (origin top-left) map to CGContext (origin bottom-left)
        cg.translateBy(x: 0, y: size)
        cg.scaleBy(x: size / CGFloat(vector.viewportWidth), y: -size / CGFloat(vector.viewportHeight))

        var drewAny = false
        for vpath in vector.paths {
            guard let cgPath = Self.buildCGPath(fromSvgPathData: vpath.pathData) else { continue }
            let fillColor = resolveLayerColor(vpath.fillColor, arscData: arscData)
            let strokeColor = resolveLayerColor(vpath.strokeColor, arscData: arscData)
            guard fillColor != nil || strokeColor != nil else { continue }

            cg.saveGState()
            if vpath.translateX != 0 || vpath.translateY != 0 {
                cg.translateBy(x: CGFloat(vpath.translateX), y: CGFloat(vpath.translateY))
            }
            if vpath.pivotX != 0 || vpath.pivotY != 0 {
                cg.translateBy(x: CGFloat(vpath.pivotX), y: CGFloat(vpath.pivotY))
            }
            if vpath.rotation != 0 {
                cg.rotate(by: CGFloat(vpath.rotation) * .pi / 180.0)
            }
            if vpath.scaleX != 1 || vpath.scaleY != 1 {
                cg.scaleBy(x: CGFloat(vpath.scaleX), y: CGFloat(vpath.scaleY))
            }
            if vpath.pivotX != 0 || vpath.pivotY != 0 {
                cg.translateBy(x: -CGFloat(vpath.pivotX), y: -CGFloat(vpath.pivotY))
            }

            if let fillColor {
                let effectiveAlpha = fillColor.alphaComponent * CGFloat(max(0, min(1, vpath.fillAlpha)))
                cg.setFillColor(fillColor.withAlphaComponent(effectiveAlpha).cgColor)
                cg.addPath(cgPath)
                cg.fillPath(using: vpath.evenOdd ? .evenOdd : .winding)
                drewAny = true
            }
            if let strokeColor, vpath.strokeWidth > 0 {
                let effectiveAlpha = strokeColor.alphaComponent * CGFloat(max(0, min(1, vpath.strokeAlpha)))
                cg.setStrokeColor(strokeColor.withAlphaComponent(effectiveAlpha).cgColor)
                cg.setLineWidth(CGFloat(vpath.strokeWidth))
                cg.addPath(cgPath)
                cg.strokePath()
                drewAny = true
            }
            cg.restoreGState()
        }

        NSGraphicsContext.restoreGraphicsState()
        guard drewAny else { return nil }
        let image = NSImage(size: NSSize(width: size, height: size))
        image.addRepresentation(rep)
        return image
    }

    // MARK: - Pure Helpers (unit-testable)

    public static func parseBaseApkPath(_ pmPathOutput: String) -> String? {
        parseApkPaths(pmPathOutput)?.base
    }

    public static func parseApkPaths(_ pmPathOutput: String) -> (base: String, splits: [String])? {
        let paths = pmPathOutput
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.hasPrefix("package:") }
            .map { String($0.dropFirst("package:".count)) }

        guard !paths.isEmpty else { return nil }
        let base = paths.first(where: { $0.hasSuffix("/base.apk") }) ?? paths[0]
        let rawSplits = paths.filter { $0 != base }

        // Keep only splits likely to contain icon drawables (density splits first, then feature splits; skip ABI/locale splits)
        let scoredSplits: [(String, Int)] = rawSplits.compactMap { path in
            let name = (path as NSString).lastPathComponent.lowercased()
            if name.contains("arm64") || name.contains("armeabi") || name.contains("x86") { return nil }
            if name.hasPrefix("split_config.") {
                if name.contains("xxxhdpi") { return (path, 100) }
                if name.contains("xxhdpi") { return (path, 90) }
                if name.contains("xhdpi") { return (path, 80) }
                if name.contains("hdpi") { return (path, 70) }
                if name.contains("mdpi") || name.contains("tvdpi") { return (path, 60) }
                // Likely a language split like split_config.en.apk / split_config.zh.apk
                return nil
            }
            // Feature split (e.g. split_chrome.apk) as secondary fallback
            return (path, 30)
        }
        let sortedSplits = scoredSplits.sorted { $0.1 > $1.1 }.map(\.0)
        return (base, sortedSplits)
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

    /// Parses SVG/Android `pathData` strings into a CoreGraphics `CGPath`.
    public static func buildCGPath(fromSvgPathData d: String) -> CGPath? {
        let chars = Array(d.utf8)
        let n = chars.count
        var i = 0

        func skipSeparators() {
            while i < n {
                let c = chars[i]
                if c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x2C {
                    i += 1
                } else {
                    break
                }
            }
        }

        func isLetter(_ c: UInt8) -> Bool {
            (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
        }

        func readNumber() -> CGFloat? {
            skipSeparators()
            guard i < n else { return nil }
            let start = i
            if chars[i] == 0x2B || chars[i] == 0x2D { i += 1 }
            var sawDigit = false
            while i < n && chars[i] >= 0x30 && chars[i] <= 0x39 {
                sawDigit = true
                i += 1
            }
            if i < n && chars[i] == 0x2E {
                i += 1
                while i < n && chars[i] >= 0x30 && chars[i] <= 0x39 {
                    sawDigit = true
                    i += 1
                }
            }
            if !sawDigit {
                i = start
                return nil
            }
            if i < n && (chars[i] == 0x65 || chars[i] == 0x45) {
                let expPos = i
                i += 1
                if i < n && (chars[i] == 0x2B || chars[i] == 0x2D) { i += 1 }
                var expDigits = false
                while i < n && chars[i] >= 0x30 && chars[i] <= 0x39 {
                    expDigits = true
                    i += 1
                }
                if !expDigits { i = expPos }
            }
            let s = String(decoding: chars[start..<i], as: UTF8.self)
            return Double(s).map { CGFloat($0) }
        }

        func readFlag() -> Bool? {
            skipSeparators()
            guard i < n else { return nil }
            if chars[i] == 0x30 { i += 1; return false }
            if chars[i] == 0x31 { i += 1; return true }
            return nil
        }

        let path = CGMutablePath()
        var cmd: UInt8 = 0
        var cx: CGFloat = 0, cy: CGFloat = 0
        var sx: CGFloat = 0, sy: CGFloat = 0
        var lastCtrlX: CGFloat = 0, lastCtrlY: CGFloat = 0
        var lastCmd: UInt8 = 0

        while true {
            skipSeparators()
            guard i < n else { break }
            if isLetter(chars[i]) {
                cmd = chars[i]
                i += 1
            } else if cmd == 0 {
                break
            }

            switch cmd {
            case UInt8(ascii: "M"), UInt8(ascii: "m"):
                guard let x = readNumber(), let y = readNumber() else { break }
                let rel = cmd == UInt8(ascii: "m")
                cx = rel ? cx + x : x
                cy = rel ? cy + y : y
                sx = cx; sy = cy
                path.move(to: CGPoint(x: cx, y: cy))
                lastCmd = cmd
                cmd = rel ? UInt8(ascii: "l") : UInt8(ascii: "L")

            case UInt8(ascii: "L"), UInt8(ascii: "l"):
                guard let x = readNumber(), let y = readNumber() else { break }
                let rel = cmd == UInt8(ascii: "l")
                cx = rel ? cx + x : x
                cy = rel ? cy + y : y
                path.addLine(to: CGPoint(x: cx, y: cy))
                lastCmd = cmd

            case UInt8(ascii: "H"), UInt8(ascii: "h"):
                guard let x = readNumber() else { break }
                cx = (cmd == UInt8(ascii: "h")) ? cx + x : x
                path.addLine(to: CGPoint(x: cx, y: cy))
                lastCmd = cmd

            case UInt8(ascii: "V"), UInt8(ascii: "v"):
                guard let y = readNumber() else { break }
                cy = (cmd == UInt8(ascii: "v")) ? cy + y : y
                path.addLine(to: CGPoint(x: cx, y: cy))
                lastCmd = cmd

            case UInt8(ascii: "C"), UInt8(ascii: "c"):
                guard let x1 = readNumber(), let y1 = readNumber(),
                      let x2 = readNumber(), let y2 = readNumber(),
                      let x = readNumber(), let y = readNumber() else { break }
                let rel = cmd == UInt8(ascii: "c")
                let c1 = CGPoint(x: rel ? cx + x1 : x1, y: rel ? cy + y1 : y1)
                let c2 = CGPoint(x: rel ? cx + x2 : x2, y: rel ? cy + y2 : y2)
                cx = rel ? cx + x : x
                cy = rel ? cy + y : y
                path.addCurve(to: CGPoint(x: cx, y: cy), control1: c1, control2: c2)
                lastCtrlX = c2.x; lastCtrlY = c2.y
                lastCmd = cmd

            case UInt8(ascii: "S"), UInt8(ascii: "s"):
                guard let x2 = readNumber(), let y2 = readNumber(),
                      let x = readNumber(), let y = readNumber() else { break }
                let rel = cmd == UInt8(ascii: "s")
                let hasPrevCubic = lastCmd == UInt8(ascii: "C") || lastCmd == UInt8(ascii: "c")
                    || lastCmd == UInt8(ascii: "S") || lastCmd == UInt8(ascii: "s")
                let c1 = hasPrevCubic ? CGPoint(x: 2 * cx - lastCtrlX, y: 2 * cy - lastCtrlY) : CGPoint(x: cx, y: cy)
                let c2 = CGPoint(x: rel ? cx + x2 : x2, y: rel ? cy + y2 : y2)
                cx = rel ? cx + x : x
                cy = rel ? cy + y : y
                path.addCurve(to: CGPoint(x: cx, y: cy), control1: c1, control2: c2)
                lastCtrlX = c2.x; lastCtrlY = c2.y
                lastCmd = cmd

            case UInt8(ascii: "Q"), UInt8(ascii: "q"):
                guard let x1 = readNumber(), let y1 = readNumber(),
                      let x = readNumber(), let y = readNumber() else { break }
                let rel = cmd == UInt8(ascii: "q")
                let c1 = CGPoint(x: rel ? cx + x1 : x1, y: rel ? cy + y1 : y1)
                cx = rel ? cx + x : x
                cy = rel ? cy + y : y
                path.addQuadCurve(to: CGPoint(x: cx, y: cy), control: c1)
                lastCtrlX = c1.x; lastCtrlY = c1.y
                lastCmd = cmd

            case UInt8(ascii: "T"), UInt8(ascii: "t"):
                guard let x = readNumber(), let y = readNumber() else { break }
                let rel = cmd == UInt8(ascii: "t")
                let hasPrevQuad = lastCmd == UInt8(ascii: "Q") || lastCmd == UInt8(ascii: "q")
                    || lastCmd == UInt8(ascii: "T") || lastCmd == UInt8(ascii: "t")
                let c1 = hasPrevQuad ? CGPoint(x: 2 * cx - lastCtrlX, y: 2 * cy - lastCtrlY) : CGPoint(x: cx, y: cy)
                cx = rel ? cx + x : x
                cy = rel ? cy + y : y
                path.addQuadCurve(to: CGPoint(x: cx, y: cy), control: c1)
                lastCtrlX = c1.x; lastCtrlY = c1.y
                lastCmd = cmd

            case UInt8(ascii: "A"), UInt8(ascii: "a"):
                guard let rxIn = readNumber(), let ryIn = readNumber(),
                      let xAxisRot = readNumber(),
                      let largeArc = readFlag(), let sweep = readFlag(),
                      let x = readNumber(), let y = readNumber() else { break }
                let rel = cmd == UInt8(ascii: "a")
                let nx = rel ? cx + x : x
                let ny = rel ? cy + y : y
                addSvgArc(to: path, from: CGPoint(x: cx, y: cy), to: CGPoint(x: nx, y: ny),
                          rx: rxIn, ry: ryIn, xAxisRotationDeg: xAxisRot, largeArc: largeArc, sweep: sweep)
                cx = nx; cy = ny
                lastCmd = cmd

            case UInt8(ascii: "Z"), UInt8(ascii: "z"):
                path.closeSubpath()
                cx = sx; cy = sy
                lastCmd = cmd
                cmd = 0

            default:
                cmd = 0
            }
        }

        return path.isEmpty ? nil : path
    }

    private static func addSvgArc(
        to path: CGMutablePath,
        from p1: CGPoint,
        to p2: CGPoint,
        rx rxIn: CGFloat,
        ry ryIn: CGFloat,
        xAxisRotationDeg: CGFloat,
        largeArc: Bool,
        sweep: Bool
    ) {
        if p1 == p2 { return }
        var rx = abs(rxIn)
        var ry = abs(ryIn)
        if rx < 1e-6 || ry < 1e-6 {
            path.addLine(to: p2)
            return
        }

        let phi = xAxisRotationDeg * .pi / 180.0
        let cosPhi = cos(phi)
        let sinPhi = sin(phi)

        let dx2 = (p1.x - p2.x) * 0.5
        let dy2 = (p1.y - p2.y) * 0.5
        let x1p = cosPhi * dx2 + sinPhi * dy2
        let y1p = -sinPhi * dx2 + cosPhi * dy2

        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1 {
            let s = sqrt(lambda)
            rx *= s
            ry *= s
        }

        let rx2 = rx * rx
        let ry2 = ry * ry
        let x1p2 = x1p * x1p
        let y1p2 = y1p * y1p

        let num = max(0, rx2 * ry2 - rx2 * y1p2 - ry2 * x1p2)
        let den = rx2 * y1p2 + ry2 * x1p2
        let coef = (largeArc == sweep ? -1.0 : 1.0) * sqrt(den > 0 ? num / den : 0)
        let cxp = coef * (rx * y1p / ry)
        let cyp = coef * -(ry * x1p / rx)

        let cx = cosPhi * cxp - sinPhi * cyp + (p1.x + p2.x) * 0.5
        let cy = sinPhi * cxp + cosPhi * cyp + (p1.y + p2.y) * 0.5

        func vecAngle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let dot = ux * vx + uy * vy
            let len = sqrt(ux * ux + uy * uy) * sqrt(vx * vx + vy * vy)
            guard len > 0 else { return 0 }
            var ang = acos(max(-1, min(1, dot / len)))
            if ux * vy - uy * vx < 0 { ang = -ang }
            return ang
        }

        let theta1 = vecAngle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
        var dTheta = vecAngle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
        if !sweep && dTheta > 0 { dTheta -= 2 * .pi }
        else if sweep && dTheta < 0 { dTheta += 2 * .pi }

        let segments = max(1, Int(ceil(abs(dTheta) / (.pi / 2.0))))
        let delta = dTheta / CGFloat(segments)
        let alpha = (4.0 / 3.0) * tan(delta / 4.0)

        var t1 = theta1
        for _ in 0..<segments {
            let t2 = t1 + delta
            let cos1 = cos(t1), sin1 = sin(t1)
            let cos2 = cos(t2), sin2 = sin(t2)

            let e1x = rx * cos1, e1y = ry * sin1
            let e2x = rx * cos2, e2y = ry * sin2
            let d1x = -rx * sin1, d1y = ry * cos1
            let d2x = -rx * sin2, d2y = ry * cos2

            let q1x = e1x + alpha * d1x, q1y = e1y + alpha * d1y
            let q2x = e2x - alpha * d2x, q2y = e2y - alpha * d2y

            func mapPt(_ px: CGFloat, _ py: CGFloat) -> CGPoint {
                CGPoint(x: cx + cosPhi * px - sinPhi * py, y: cy + sinPhi * px + cosPhi * py)
            }

            path.addCurve(to: mapPt(e2x, e2y), control1: mapPt(q1x, q1y), control2: mapPt(q2x, q2y))
            t1 = t2
        }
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
