import Foundation

/// Minimal pure-Swift parser for Android binary AXML (AndroidManifest.xml / adaptive-icon XML)
/// and resources.arsc, supporting modern AAPT2 shortened resource paths (res/xx.webp),
/// FLAG_SPARSE, FLAG_OFFSET16, and FLAG_COMPACT entries.
public enum AndroidBinaryResourceParser {
    public enum ResolvedValue: Equatable, Sendable {
        case filePath(String)
        case color(UInt32)
        case reference(UInt32)
    }

    public struct AdaptiveIconRefs: Equatable, Sendable {
        public let foreground: ResolvedValue?
        public let background: ResolvedValue?
    }

    public struct VectorPath: Equatable, Sendable {
        public let pathData: String
        public let fillColor: ResolvedValue?
        public let strokeColor: ResolvedValue?
        public let strokeWidth: Float
        public let fillAlpha: Float
        public let strokeAlpha: Float
        public let evenOdd: Bool
        public let translateX: Float
        public let translateY: Float
        public let scaleX: Float
        public let scaleY: Float
        public let pivotX: Float
        public let pivotY: Float
        public let rotation: Float
    }

    public struct VectorDrawable: Equatable, Sendable {
        public let viewportWidth: Float
        public let viewportHeight: Float
        public let paths: [VectorPath]
    }

    // Standard Android attribute resource IDs
    private static let attrLabel: UInt32 = 0x0101_0001
    private static let attrIcon: UInt32 = 0x0101_0002
    private static let attrSrc: UInt32 = 0x0101_0119
    private static let attrDrawable: UInt32 = 0x0101_0199
    private static let attrRoundIcon: UInt32 = 0x0101_052c
    private static let attrViewportWidth: UInt32 = 0x0101_0402
    private static let attrViewportHeight: UInt32 = 0x0101_0403
    private static let attrFillColor: UInt32 = 0x0101_0404
    private static let attrPathData: UInt32 = 0x0101_0405
    private static let attrStrokeColor: UInt32 = 0x0101_0406
    private static let attrStrokeWidth: UInt32 = 0x0101_0407
    private static let attrStrokeAlpha: UInt32 = 0x0101_04cb
    private static let attrFillAlpha: UInt32 = 0x0101_04cc
    private static let attrFillType: UInt32 = 0x0101_051e
    private static let attrPivotX: UInt32 = 0x0101_01b5
    private static let attrPivotY: UInt32 = 0x0101_01b6
    private static let attrScaleX: UInt32 = 0x0101_0324
    private static let attrScaleY: UInt32 = 0x0101_0325
    private static let attrRotation: UInt32 = 0x0101_0326
    private static let attrTranslateX: UInt32 = 0x0101_045a
    private static let attrTranslateY: UInt32 = 0x0101_045b

    /// Parses binary AndroidManifest.xml and returns icon resource IDs in preference order
    /// (roundIcon first, then icon).
    public static func parseManifestIconIds(from data: Data) -> [UInt32] {
        guard data.count >= 8, data.u16(0) == 0x0003 else { return [] }

        var strings: [String] = []
        var resMap: [UInt32] = []
        var roundIcon: UInt32?
        var icon: UInt32?

        var offset = Int(data.u16(2))
        while offset + 8 <= data.count {
            let type = data.u16(offset)
            let headerSize = Int(data.u16(offset + 2))
            let chunkSize = Int(data.u32(offset + 4))
            guard chunkSize >= 8, offset + chunkSize <= data.count else { break }

            switch type {
            case 0x0001: // RES_STRING_POOL_TYPE
                strings = parseStringPool(data: data, chunkOffset: offset, chunkSize: chunkSize)
            case 0x0180: // RES_XML_RESOURCE_MAP_TYPE
                let count = max(0, (chunkSize - headerSize) / 4)
                resMap = (0..<count).map { data.u32(offset + headerSize + $0 * 4) }
            case 0x0102: // RES_XML_START_ELEMENT_TYPE
                let ext = offset + headerSize
                guard ext + 20 <= offset + chunkSize else { break }
                let nameIdx = Int(data.u32(ext + 4))
                let elemName = (nameIdx >= 0 && nameIdx < strings.count) ? strings[nameIdx] : ""
                if elemName == "application" {
                    let attrStart = Int(data.u16(ext + 8))
                    let attrSize = Int(data.u16(ext + 10))
                    let attrCount = Int(data.u16(ext + 12))
                    if attrSize >= 20 {
                        for i in 0..<attrCount {
                            let aOff = ext + attrStart + i * attrSize
                            guard aOff + 20 <= offset + chunkSize else { break }
                            let aNameIdx = Int(data.u32(aOff + 4))
                            let dataType = data[aOff + 15]
                            let valData = data.u32(aOff + 16)
                            guard dataType == 0x01, valData != 0 else { continue }

                            let attrId = (aNameIdx >= 0 && aNameIdx < resMap.count) ? resMap[aNameIdx] : 0
                            let attrName = (aNameIdx >= 0 && aNameIdx < strings.count) ? strings[aNameIdx] : ""
                            if attrId == attrRoundIcon || attrName == "roundIcon" {
                                roundIcon = valData
                            } else if attrId == attrIcon || attrName == "icon" {
                                icon = valData
                            }
                        }
                    }
                }
            default:
                break
            }

            offset += chunkSize
        }

        var ids: [UInt32] = []
        if let r = roundIcon { ids.append(r) }
        if let i = icon, i != roundIcon { ids.append(i) }
        return ids
    }

    /// Parses binary AndroidManifest.xml and resolves `<application android:label="...">`
    /// using either an inline string or `resources.arsc`.
    public static func parseManifestLabel(from data: Data, arscData: Data?) -> String? {
        guard data.count >= 8, data.u16(0) == 0x0003 else { return nil }

        var strings: [String] = []
        var resMap: [UInt32] = []
        var labelRef: UInt32?
        var directLabel: String?

        var offset = Int(data.u16(2))
        while offset + 8 <= data.count {
            let type = data.u16(offset)
            let headerSize = Int(data.u16(offset + 2))
            let chunkSize = Int(data.u32(offset + 4))
            guard chunkSize >= 8, offset + chunkSize <= data.count else { break }

            switch type {
            case 0x0001:
                strings = parseStringPool(data: data, chunkOffset: offset, chunkSize: chunkSize)
            case 0x0180:
                let count = max(0, (chunkSize - headerSize) / 4)
                resMap = (0..<count).map { data.u32(offset + headerSize + $0 * 4) }
            case 0x0102:
                let ext = offset + headerSize
                guard ext + 20 <= offset + chunkSize else { break }
                let nameIdx = Int(data.u32(ext + 4))
                let elemName = (nameIdx >= 0 && nameIdx < strings.count) ? strings[nameIdx] : ""
                if elemName == "application" {
                    let attrStart = Int(data.u16(ext + 8))
                    let attrSize = Int(data.u16(ext + 10))
                    let attrCount = Int(data.u16(ext + 12))
                    if attrSize >= 20 {
                        for i in 0..<attrCount {
                            let aOff = ext + attrStart + i * attrSize
                            guard aOff + 20 <= offset + chunkSize else { break }
                            let aNameIdx = Int(data.u32(aOff + 4))
                            let attrId = (aNameIdx >= 0 && aNameIdx < resMap.count) ? resMap[aNameIdx] : 0
                            let attrName = (aNameIdx >= 0 && aNameIdx < strings.count) ? strings[aNameIdx] : ""
                            guard attrId == attrLabel || attrName == "label" else { continue }

                            let dataType = data[aOff + 15]
                            let valData = data.u32(aOff + 16)
                            if dataType == 0x03, Int(valData) < strings.count {
                                let s = strings[Int(valData)].trimmingCharacters(in: .whitespacesAndNewlines)
                                if !s.isEmpty { directLabel = s }
                            } else if dataType == 0x01, valData != 0 {
                                labelRef = valData
                            }
                        }
                    }
                }
            default:
                break
            }
            offset += chunkSize
        }

        if let directLabel { return directLabel }
        if let labelRef, let arscData {
            return resolveStringValues(resourceId: labelRef, in: arscData).first
        }
        return nil
    }

    /// Parses a binary adaptive-icon XML (e.g. res/a1.xml) for foreground/background drawable refs or colors.
    /// Supports both `<foreground android:drawable="..."/>` and nested `<foreground><bitmap android:src="..."/></foreground>`.
    public static func parseAdaptiveIcon(from data: Data) -> AdaptiveIconRefs? {
        guard data.count >= 8, data.u16(0) == 0x0003 else { return nil }

        enum LayerScope { case none, foreground, background }

        var strings: [String] = []
        var resMap: [UInt32] = []
        var foreground: ResolvedValue?
        var background: ResolvedValue?
        var scope: LayerScope = .none

        var offset = Int(data.u16(2))
        while offset + 8 <= data.count {
            let type = data.u16(offset)
            let headerSize = Int(data.u16(offset + 2))
            let chunkSize = Int(data.u32(offset + 4))
            guard chunkSize >= 8, offset + chunkSize <= data.count else { break }

            switch type {
            case 0x0001:
                strings = parseStringPool(data: data, chunkOffset: offset, chunkSize: chunkSize)
            case 0x0180:
                let count = max(0, (chunkSize - headerSize) / 4)
                resMap = (0..<count).map { data.u32(offset + headerSize + $0 * 4) }
            case 0x0102:
                let ext = offset + headerSize
                guard ext + 20 <= offset + chunkSize else { break }
                let nameIdx = Int(data.u32(ext + 4))
                let elemName = (nameIdx >= 0 && nameIdx < strings.count) ? strings[nameIdx] : ""
                if elemName == "foreground" {
                    scope = .foreground
                } else if elemName == "background" {
                    scope = .background
                }

                if scope != .none {
                    let attrStart = Int(data.u16(ext + 8))
                    let attrSize = Int(data.u16(ext + 10))
                    let attrCount = Int(data.u16(ext + 12))
                    if attrSize >= 20 {
                        for i in 0..<attrCount {
                            let aOff = ext + attrStart + i * attrSize
                            guard aOff + 20 <= offset + chunkSize else { break }
                            let aNameIdx = Int(data.u32(aOff + 4))
                            let attrId = (aNameIdx >= 0 && aNameIdx < resMap.count) ? resMap[aNameIdx] : 0
                            let attrName = (aNameIdx >= 0 && aNameIdx < strings.count) ? strings[aNameIdx] : ""
                            let isDrawableAttr = attrId == attrDrawable || attrName == "drawable"
                            let isSrcAttr = attrId == attrSrc || attrName == "src"
                            guard isDrawableAttr || isSrcAttr else { continue }

                            let dataType = data[aOff + 15]
                            let valData = data.u32(aOff + 16)
                            let resolved: ResolvedValue?
                            if dataType == 0x01 && valData != 0 {
                                resolved = .reference(valData)
                            } else if dataType >= 0x1c && dataType <= 0x1f {
                                resolved = .color(valData)
                            } else if dataType == 0x03 && Int(valData) < strings.count {
                                resolved = .filePath(strings[Int(valData)])
                            } else {
                                resolved = nil
                            }

                            if let resolved {
                                if scope == .foreground && foreground == nil { foreground = resolved }
                                if scope == .background && background == nil { background = resolved }
                            }
                        }
                    }
                }
            case 0x0103: // RES_XML_END_ELEMENT_TYPE
                let ext = offset + headerSize
                guard ext + 8 <= offset + chunkSize else { break }
                let nameIdx = Int(data.u32(ext + 4))
                let elemName = (nameIdx >= 0 && nameIdx < strings.count) ? strings[nameIdx] : ""
                if (elemName == "foreground" && scope == .foreground)
                    || (elemName == "background" && scope == .background) {
                    scope = .none
                }
            default:
                break
            }

            offset += chunkSize
        }

        if foreground == nil && background == nil { return nil }
        return AdaptiveIconRefs(foreground: foreground, background: background)
    }

    /// Parses a binary Android VectorDrawable XML (`<vector>`) into paths and group transforms.
    public static func parseVectorDrawable(from data: Data) -> VectorDrawable? {
        guard data.count >= 8, data.u16(0) == 0x0003 else { return nil }

        struct GroupTransform {
            var tx: Float = 0
            var ty: Float = 0
            var sx: Float = 1
            var sy: Float = 1
            var px: Float = 0
            var py: Float = 0
            var rot: Float = 0
        }

        var strings: [String] = []
        var resMap: [UInt32] = []
        var isVector = false
        var viewportWidth: Float = 0
        var viewportHeight: Float = 0
        var paths: [VectorPath] = []
        var groupStack: [GroupTransform] = []

        var offset = Int(data.u16(2))
        while offset + 8 <= data.count {
            let type = data.u16(offset)
            let headerSize = Int(data.u16(offset + 2))
            let chunkSize = Int(data.u32(offset + 4))
            guard chunkSize >= 8, offset + chunkSize <= data.count else { break }

            switch type {
            case 0x0001:
                strings = parseStringPool(data: data, chunkOffset: offset, chunkSize: chunkSize)
            case 0x0180:
                let count = max(0, (chunkSize - headerSize) / 4)
                resMap = (0..<count).map { data.u32(offset + headerSize + $0 * 4) }
            case 0x0102:
                let ext = offset + headerSize
                guard ext + 20 <= offset + chunkSize else { break }
                let nameIdx = Int(data.u32(ext + 4))
                let elemName = (nameIdx >= 0 && nameIdx < strings.count) ? strings[nameIdx] : ""
                let attrStart = Int(data.u16(ext + 8))
                let attrSize = Int(data.u16(ext + 10))
                let attrCount = Int(data.u16(ext + 12))

                func readFloat(_ dt: UInt8, _ raw: UInt32) -> Float? {
                    if dt == 0x04 { return Float(bitPattern: raw) }
                    if dt == 0x10 || dt == 0x11 { return Float(Int32(bitPattern: raw)) }
                    return nil
                }

                func readColor(_ dt: UInt8, _ raw: UInt32) -> ResolvedValue? {
                    if dt >= 0x1c && dt <= 0x1f { return .color(raw) }
                    if dt == 0x01 && raw != 0 { return .reference(raw) }
                    return nil
                }

                if elemName == "vector", attrSize >= 20 {
                    isVector = true
                    for i in 0..<attrCount {
                        let aOff = ext + attrStart + i * attrSize
                        guard aOff + 20 <= offset + chunkSize else { break }
                        let aNameIdx = Int(data.u32(aOff + 4))
                        let attrId = (aNameIdx >= 0 && aNameIdx < resMap.count) ? resMap[aNameIdx] : 0
                        let attrName = (aNameIdx >= 0 && aNameIdx < strings.count) ? strings[aNameIdx] : ""
                        let dt = data[aOff + 15]
                        let vd = data.u32(aOff + 16)
                        if attrId == attrViewportWidth || attrName == "viewportWidth", let f = readFloat(dt, vd) {
                            viewportWidth = f
                        } else if attrId == attrViewportHeight || attrName == "viewportHeight", let f = readFloat(dt, vd) {
                            viewportHeight = f
                        }
                    }
                } else if elemName == "group", attrSize >= 20 {
                    var g = GroupTransform()
                    for i in 0..<attrCount {
                        let aOff = ext + attrStart + i * attrSize
                        guard aOff + 20 <= offset + chunkSize else { break }
                        let aNameIdx = Int(data.u32(aOff + 4))
                        let attrId = (aNameIdx >= 0 && aNameIdx < resMap.count) ? resMap[aNameIdx] : 0
                        let attrName = (aNameIdx >= 0 && aNameIdx < strings.count) ? strings[aNameIdx] : ""
                        let dt = data[aOff + 15]
                        let vd = data.u32(aOff + 16)
                        if (attrId == attrTranslateX || attrName == "translateX"), let f = readFloat(dt, vd) { g.tx = f }
                        else if (attrId == attrTranslateY || attrName == "translateY"), let f = readFloat(dt, vd) { g.ty = f }
                        else if (attrId == attrScaleX || attrName == "scaleX"), let f = readFloat(dt, vd) { g.sx = f }
                        else if (attrId == attrScaleY || attrName == "scaleY"), let f = readFloat(dt, vd) { g.sy = f }
                        else if (attrId == attrPivotX || attrName == "pivotX"), let f = readFloat(dt, vd) { g.px = f }
                        else if (attrId == attrPivotY || attrName == "pivotY"), let f = readFloat(dt, vd) { g.py = f }
                        else if (attrId == attrRotation || attrName == "rotation"), let f = readFloat(dt, vd) { g.rot = f }
                    }
                    groupStack.append(g)
                } else if elemName == "path", attrSize >= 20 {
                    var pathData = ""
                    var fillColor: ResolvedValue?
                    var strokeColor: ResolvedValue?
                    var strokeWidth: Float = 0
                    var fillAlpha: Float = 1
                    var strokeAlpha: Float = 1
                    var evenOdd = false

                    for i in 0..<attrCount {
                        let aOff = ext + attrStart + i * attrSize
                        guard aOff + 20 <= offset + chunkSize else { break }
                        let aNameIdx = Int(data.u32(aOff + 4))
                        let attrId = (aNameIdx >= 0 && aNameIdx < resMap.count) ? resMap[aNameIdx] : 0
                        let attrName = (aNameIdx >= 0 && aNameIdx < strings.count) ? strings[aNameIdx] : ""
                        let dt = data[aOff + 15]
                        let vd = data.u32(aOff + 16)

                        if (attrId == attrPathData || attrName == "pathData"), dt == 0x03, Int(vd) < strings.count {
                            pathData = strings[Int(vd)]
                        } else if attrId == attrFillColor || attrName == "fillColor" {
                            fillColor = readColor(dt, vd)
                        } else if attrId == attrStrokeColor || attrName == "strokeColor" {
                            strokeColor = readColor(dt, vd)
                        } else if (attrId == attrStrokeWidth || attrName == "strokeWidth"), let f = readFloat(dt, vd) {
                            strokeWidth = f
                        } else if (attrId == attrFillAlpha || attrName == "fillAlpha"), let f = readFloat(dt, vd) {
                            fillAlpha = f
                        } else if (attrId == attrStrokeAlpha || attrName == "strokeAlpha"), let f = readFloat(dt, vd) {
                            strokeAlpha = f
                        } else if attrId == attrFillType || attrName == "fillType" {
                            evenOdd = (vd == 1)
                        }
                    }

                    if !pathData.isEmpty && (fillColor != nil || strokeColor != nil) {
                        // Combine active group transforms (common case: 0 or 1 group)
                        var tx: Float = 0, ty: Float = 0, sx: Float = 1, sy: Float = 1, px: Float = 0, py: Float = 0, rot: Float = 0
                        for g in groupStack {
                            tx += g.tx; ty += g.ty
                            sx *= g.sx; sy *= g.sy
                            px = g.px; py = g.py
                            rot += g.rot
                        }
                        paths.append(VectorPath(
                            pathData: pathData,
                            fillColor: fillColor,
                            strokeColor: strokeColor,
                            strokeWidth: strokeWidth,
                            fillAlpha: fillAlpha,
                            strokeAlpha: strokeAlpha,
                            evenOdd: evenOdd,
                            translateX: tx,
                            translateY: ty,
                            scaleX: sx,
                            scaleY: sy,
                            pivotX: px,
                            pivotY: py,
                            rotation: rot
                        ))
                    }
                }
            case 0x0103:
                let ext = offset + headerSize
                guard ext + 8 <= offset + chunkSize else { break }
                let nameIdx = Int(data.u32(ext + 4))
                let elemName = (nameIdx >= 0 && nameIdx < strings.count) ? strings[nameIdx] : ""
                if elemName == "group", !groupStack.isEmpty {
                    groupStack.removeLast()
                }
            default:
                break
            }

            offset += chunkSize
        }

        guard isVector, viewportWidth > 0, viewportHeight > 0, !paths.isEmpty else { return nil }
        return VectorDrawable(viewportWidth: viewportWidth, viewportHeight: viewportHeight, paths: paths)
    }

    /// Resolves a string resource ID (e.g. `android:label`) in `resources.arsc`, preferring
    /// Simplified Chinese (`zh`), default locale, or English (`en`) non-empty strings.
    public static func resolveStringValues(resourceId: UInt32, in arsc: Data) -> [String] {
        guard arsc.count >= 12, arsc.u16(0) == 0x0002 else { return [] }

        let targetPkg = (resourceId >> 24) & 0xFF
        let targetType = (resourceId >> 16) & 0xFF
        let targetEntry = Int(resourceId & 0xFFFF)

        var globalStrings: [String] = []
        var candidates: [(text: String, score: Int)] = []

        var offset = Int(arsc.u16(2))
        while offset + 8 <= arsc.count {
            let type = arsc.u16(offset)
            let headerSize = Int(arsc.u16(offset + 2))
            let chunkSize = Int(arsc.u32(offset + 4))
            guard chunkSize >= 8, offset + chunkSize <= arsc.count else { break }

            if type == 0x0001 {
                globalStrings = parseStringPool(data: arsc, chunkOffset: offset, chunkSize: chunkSize)
            } else if type == 0x0200 {
                let pkgId = arsc.u32(offset + 8)
                if pkgId == targetPkg {
                    var childOff = offset + headerSize
                    let pkgEnd = offset + chunkSize
                    while childOff + 8 <= pkgEnd {
                        let cType = arsc.u16(childOff)
                        let cHeaderSize = Int(arsc.u16(childOff + 2))
                        let cSize = Int(arsc.u32(childOff + 4))
                        guard cSize >= 8, childOff + cSize <= pkgEnd else { break }

                        if cType == 0x0201 {
                            let typeId = UInt32(arsc[childOff + 8])
                            if typeId == targetType {
                                let flags = arsc[childOff + 9]
                                let entryCount = Int(arsc.u32(childOff + 12))
                                let entriesStart = Int(arsc.u32(childOff + 16))

                                // ResTable_config.locale sits at childOff + 28 (2-byte lang + 2-byte country)
                                let lang0 = (childOff + 30 <= childOff + cHeaderSize) ? arsc[childOff + 28] : 0
                                let lang1 = (childOff + 30 <= childOff + cHeaderSize) ? arsc[childOff + 29] : 0
                                let country0 = (childOff + 32 <= childOff + cHeaderSize) ? arsc[childOff + 30] : 0
                                let country1 = (childOff + 32 <= childOff + cHeaderSize) ? arsc[childOff + 31] : 0

                                if let relEntryOffset = lookupEntryOffset(
                                    data: arsc,
                                    tableStart: childOff + cHeaderSize,
                                    tableEnd: childOff + entriesStart,
                                    flags: flags,
                                    entryCount: entryCount,
                                    targetIndex: targetEntry
                                ) {
                                    let absEntry = childOff + entriesStart + relEntryOffset
                                    if let val = decodeTableEntry(
                                        data: arsc,
                                        entryOffset: absEntry,
                                        limit: childOff + cSize,
                                        globalStrings: globalStrings
                                    ), case .filePath(let rawText) = val {
                                        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                                        if !text.isEmpty {
                                            let score: Int
                                            if lang0 == UInt8(ascii: "z") && lang1 == UInt8(ascii: "h") {
                                                if country0 == UInt8(ascii: "C") && country1 == UInt8(ascii: "N") {
                                                    score = 100
                                                } else if country0 == 0 && country1 == 0 {
                                                    score = 95
                                                } else {
                                                    score = 90
                                                }
                                            } else if lang0 == 0 && lang1 == 0 {
                                                score = 80
                                            } else if lang0 == UInt8(ascii: "e") && lang1 == UInt8(ascii: "n") {
                                                score = 70
                                            } else {
                                                score = 10
                                            }
                                            candidates.append((text, score))
                                        }
                                    }
                                }
                            }
                        }
                        childOff += cSize
                    }
                }
            }
            offset += chunkSize
        }

        let sorted = candidates.sorted { $0.score > $1.score }
        var seen: [String] = []
        for item in sorted where !seen.contains(item.text) {
            seen.append(item.text)
        }
        return seen
    }

    /// Resolves a resource ID (e.g. 0x7f0e0001) in resources.arsc and returns candidate values
    /// sorted by preference (high-density raster PNG/WebP first, then XML / color).
    public static func resolveResourceValues(resourceId: UInt32, in arsc: Data) -> [ResolvedValue] {
        guard arsc.count >= 12, arsc.u16(0) == 0x0002 else { return [] }

        let targetPkg = (resourceId >> 24) & 0xFF
        let targetType = (resourceId >> 16) & 0xFF
        let targetEntry = Int(resourceId & 0xFFFF)

        var globalStrings: [String] = []
        var candidates: [(value: ResolvedValue, score: Int)] = []

        var offset = Int(arsc.u16(2))
        while offset + 8 <= arsc.count {
            let type = arsc.u16(offset)
            let headerSize = Int(arsc.u16(offset + 2))
            let chunkSize = Int(arsc.u32(offset + 4))
            guard chunkSize >= 8, offset + chunkSize <= arsc.count else { break }

            if type == 0x0001 {
                globalStrings = parseStringPool(data: arsc, chunkOffset: offset, chunkSize: chunkSize)
            } else if type == 0x0200 { // RES_TABLE_PACKAGE_TYPE
                let pkgId = arsc.u32(offset + 8)
                if pkgId == targetPkg {
                    var childOff = offset + headerSize
                    let pkgEnd = offset + chunkSize
                    while childOff + 8 <= pkgEnd {
                        let cType = arsc.u16(childOff)
                        let cHeaderSize = Int(arsc.u16(childOff + 2))
                        let cSize = Int(arsc.u32(childOff + 4))
                        guard cSize >= 8, childOff + cSize <= pkgEnd else { break }

                        if cType == 0x0201 { // RES_TABLE_TYPE_TYPE
                            let typeId = UInt32(arsc[childOff + 8])
                            if typeId == targetType {
                                let flags = arsc[childOff + 9]
                                let entryCount = Int(arsc.u32(childOff + 12))
                                let entriesStart = Int(arsc.u32(childOff + 16))
                                let density = (childOff + 36 <= childOff + cHeaderSize) ? arsc.u16(childOff + 34) : 0

                                if let relEntryOffset = lookupEntryOffset(
                                    data: arsc,
                                    tableStart: childOff + cHeaderSize,
                                    tableEnd: childOff + entriesStart,
                                    flags: flags,
                                    entryCount: entryCount,
                                    targetIndex: targetEntry
                                ) {
                                    let absEntry = childOff + entriesStart + relEntryOffset
                                    if let val = decodeTableEntry(
                                        data: arsc,
                                        entryOffset: absEntry,
                                        limit: childOff + cSize,
                                        globalStrings: globalStrings
                                    ) {
                                        let score = scoreCandidate(val, density: density)
                                        candidates.append((val, score))
                                    }
                                }
                            }
                        }

                        childOff += cSize
                    }
                }
            }

            offset += chunkSize
        }

        // Deduplicate while preserving highest score order
        let sorted = candidates.sorted { $0.score > $1.score }
        var seen: [ResolvedValue] = []
        for item in sorted where !seen.contains(item.value) {
            seen.append(item.value)
        }
        return seen
    }

    // MARK: - Internal Binary Decoders

    private static func lookupEntryOffset(
        data: Data,
        tableStart: Int,
        tableEnd: Int,
        flags: UInt8,
        entryCount: Int,
        targetIndex: Int
    ) -> Int? {
        let isSparse = (flags & 0x01) != 0
        let isOffset16 = (flags & 0x02) != 0

        if isSparse {
            for i in 0..<entryCount {
                let p = tableStart + i * 4
                guard p + 4 <= tableEnd else { break }
                let idx = Int(data.u16(p))
                if idx == targetIndex {
                    let off16 = Int(data.u16(p + 2))
                    return off16 == 0xFFFF ? nil : off16 * 4
                }
            }
            return nil
        } else if isOffset16 {
            guard targetIndex < entryCount else { return nil }
            let p = tableStart + targetIndex * 2
            guard p + 2 <= tableEnd else { return nil }
            let off16 = Int(data.u16(p))
            return off16 == 0xFFFF ? nil : off16 * 4
        } else {
            guard targetIndex < entryCount else { return nil }
            let p = tableStart + targetIndex * 4
            guard p + 4 <= tableEnd else { return nil }
            let off32 = data.u32(p)
            return off32 == 0xFFFF_FFFF ? nil : Int(off32)
        }
    }

    private static func decodeTableEntry(
        data: Data,
        entryOffset: Int,
        limit: Int,
        globalStrings: [String]
    ) -> ResolvedValue? {
        guard entryOffset + 8 <= limit else { return nil }
        let entryFlags = data.u16(entryOffset + 2)
        let isCompact = (entryFlags & 0x0008) != 0
        let isComplex = (entryFlags & 0x0001) != 0

        let dataType: UInt8
        let valData: UInt32

        if isCompact {
            // Compact entry (8 bytes): uint16 key, uint16 flags (dataType in high byte), uint32 data
            dataType = UInt8((entryFlags >> 8) & 0xFF)
            valData = data.u32(entryOffset + 4)
        } else {
            guard !isComplex else { return nil }
            let entrySize = Int(data.u16(entryOffset))
            let valOff = entryOffset + entrySize
            guard valOff + 8 <= limit else { return nil }
            dataType = data[valOff + 3]
            valData = data.u32(valOff + 4)
        }

        switch dataType {
        case 0x03: // TYPE_STRING
            let idx = Int(valData)
            guard idx >= 0 && idx < globalStrings.count else { return nil }
            return .filePath(globalStrings[idx])
        case 0x01: // TYPE_REFERENCE
            return valData != 0 ? .reference(valData) : nil
        case 0x1c...0x1f: // TYPE_INT_COLOR_*
            return .color(valData)
        default:
            return nil
        }
    }

    private static func scoreCandidate(_ value: ResolvedValue, density: UInt16) -> Int {
        var score = 0
        switch value {
        case .filePath(let path):
            let lower = path.lowercased()
            if lower.hasSuffix(".png") || lower.hasSuffix(".webp") {
                score += 200
            } else if lower.hasSuffix(".xml") {
                score += 100
            } else {
                score += 10
            }
        case .reference:
            score += 50
        case .color:
            score += 20
        }

        switch density {
        case 640: score += 60 // xxxhdpi
        case 480: score += 50 // xxhdpi
        case 320: score += 40 // xhdpi
        case 240: score += 30 // hdpi
        case 160: score += 20 // mdpi
        case 65534: score += 15 // anydpi
        default: score += 5
        }
        return score
    }

    public static func parseStringPool(data: Data, chunkOffset: Int, chunkSize: Int) -> [String] {
        guard chunkOffset + 28 <= data.count else { return [] }
        let stringCount = Int(data.u32(chunkOffset + 8))
        let flags = data.u32(chunkOffset + 16)
        let stringsStart = Int(data.u32(chunkOffset + 20))
        let isUTF8 = (flags & 0x0000_0100) != 0

        let offsetsBase = chunkOffset + 28
        let poolBase = chunkOffset + stringsStart
        let chunkEnd = min(data.count, chunkOffset + chunkSize)
        guard offsetsBase + stringCount * 4 <= chunkEnd else { return [] }

        var result: [String] = []
        result.reserveCapacity(stringCount)

        for i in 0..<stringCount {
            let strRel = Int(data.u32(offsetsBase + i * 4))
            var p = poolBase + strRel
            guard p < chunkEnd else {
                result.append("")
                continue
            }

            if isUTF8 {
                // Skip UTF-16 length (1 or 2 bytes)
                if (data[p] & 0x80) != 0 { p += 2 } else { p += 1 }
                guard p < chunkEnd else { result.append(""); continue }
                // Read UTF-8 byte length (1 or 2 bytes)
                let byteLen: Int
                if (data[p] & 0x80) != 0 {
                    guard p + 1 < chunkEnd else { result.append(""); continue }
                    byteLen = (Int(data[p] & 0x7F) << 8) | Int(data[p + 1])
                    p += 2
                } else {
                    byteLen = Int(data[p])
                    p += 1
                }
                guard p + byteLen <= chunkEnd else { result.append(""); continue }
                let slice = data.subdata(in: p..<(p + byteLen))
                result.append(String(data: slice, encoding: .utf8) ?? "")
            } else {
                guard p + 2 <= chunkEnd else { result.append(""); continue }
                let first = Int(data.u16(p))
                let charLen: Int
                if (first & 0x8000) != 0 {
                    guard p + 4 <= chunkEnd else { result.append(""); continue }
                    charLen = ((first & 0x7FFF) << 16) | Int(data.u16(p + 2))
                    p += 4
                } else {
                    charLen = first
                    p += 2
                }
                let byteLen = charLen * 2
                guard p + byteLen <= chunkEnd else { result.append(""); continue }
                let slice = data.subdata(in: p..<(p + byteLen))
                result.append(String(data: slice, encoding: .utf16LittleEndian) ?? "")
            }
        }
        return result
    }
}

private extension Data {
    func u16(_ offset: Int) -> UInt16 {
        guard offset + 2 <= count else { return 0 }
        return UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func u32(_ offset: Int) -> UInt32 {
        guard offset + 4 <= count else { return 0 }
        return UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }
}
