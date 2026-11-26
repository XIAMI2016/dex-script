#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Renders a crisp macOS HIG squircle app icon for DexBar:
// Deep blue-to-teal gradient + minimalist phone & floating virtual screen window + green connected dot.

let scriptDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let outDir = scriptDir.appendingPathComponent("Resources")
let icnsURL = outDir.appendingPathComponent("AppIcon.icns")

try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func renderIcon(pixelSize: Int) -> Data? {
    let s = CGFloat(pixelSize)
    guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else { return nil }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS icon standard safe inset (~10% padding on 1024px canvas)
    let pad = s * 0.098
    let cardRect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let cornerRadius = cardRect.width * 0.225
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Soft drop shadow behind icon tile
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.018), blur: s * 0.032, color: NSColor.black.withAlphaComponent(0.30).cgColor)
    ctx.addPath(cardPath)
    ctx.setFillColor(NSColor(calibratedRed: 0.09, green: 0.34, blue: 0.78, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Gradient fill inside squircle (sapphire blue -> vibrant cyan-teal)
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let colors = [
        NSColor(calibratedRed: 0.09, green: 0.20, blue: 0.56, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.11, green: 0.45, blue: 0.88, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.06, green: 0.66, blue: 0.72, alpha: 1.0).cgColor
    ] as CFArray
    let locations: [CGFloat] = [0.0, 0.52, 1.0]
    if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: cardRect.minX, y: cardRect.minY),
            end: CGPoint(x: cardRect.maxX, y: cardRect.maxY),
            options: []
        )
    }

    // Subtle top ambient glow
    let glowColors = [
        NSColor.white.withAlphaComponent(0.24).cgColor,
        NSColor.white.withAlphaComponent(0.0).cgColor
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: cardRect.midX, y: cardRect.maxY * 0.98),
            startRadius: 0,
            endCenter: CGPoint(x: cardRect.midX, y: cardRect.maxY * 0.98),
            endRadius: cardRect.width * 0.72,
            options: []
        )
    }

    // Floating virtual app window card (back-right, frosted glass look)
    let winW = cardRect.width * 0.50
    let winH = cardRect.height * 0.40
    let winX = cardRect.minX + cardRect.width * 0.37
    let winY = cardRect.minY + cardRect.height * 0.36
    let winRect = CGRect(x: winX, y: winY, width: winW, height: winH)
    let winRadius = s * 0.048
    let winPath = CGPath(roundedRect: winRect, cornerWidth: winRadius, cornerHeight: winRadius, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.035, color: NSColor.black.withAlphaComponent(0.22).cgColor)
    ctx.addPath(winPath)
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.28).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.addPath(winPath)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.55).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.strokePath()

    // Tiny macOS traffic-light dots inside the floating window
    let dotR = s * 0.014
    let dotY = winRect.maxY - s * 0.046
    let dotStartX = winRect.minX + s * 0.048
    let dotSpacing = s * 0.038
    let dotColors: [NSColor] = [
        NSColor(calibratedRed: 1.0, green: 0.38, blue: 0.34, alpha: 0.92),
        NSColor(calibratedRed: 1.0, green: 0.74, blue: 0.18, alpha: 0.92),
        NSColor(calibratedRed: 0.18, green: 0.80, blue: 0.40, alpha: 0.92)
    ]
    for (i, c) in dotColors.enumerated() {
        let cx = dotStartX + CGFloat(i) * dotSpacing
        ctx.setFillColor(c.cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2))
    }

    // Subtle content bars inside the floating window
    let barColor = NSColor.white.withAlphaComponent(0.55).cgColor
    ctx.setFillColor(barColor)
    let bar1 = CGRect(x: winRect.minX + s * 0.048, y: winRect.midY - s * 0.01, width: winW * 0.56, height: s * 0.026)
    ctx.addPath(CGPath(roundedRect: bar1, cornerWidth: s * 0.013, cornerHeight: s * 0.013, transform: nil))
    ctx.fillPath()
    let bar2 = CGRect(x: winRect.minX + s * 0.048, y: winRect.midY - s * 0.065, width: winW * 0.38, height: s * 0.022)
    ctx.addPath(CGPath(roundedRect: bar2, cornerWidth: s * 0.011, cornerHeight: s * 0.011, transform: nil))
    ctx.fillPath()

    // Front-left crisp white smartphone body
    let phoneW = cardRect.width * 0.36
    let phoneH = cardRect.height * 0.62
    let phoneX = cardRect.minX + cardRect.width * 0.14
    let phoneY = cardRect.minY + cardRect.height * 0.18
    let phoneRect = CGRect(x: phoneX, y: phoneY, width: phoneW, height: phoneH)
    let phoneRadius = s * 0.056
    let phonePath = CGPath(roundedRect: phoneRect, cornerWidth: phoneRadius, cornerHeight: phoneRadius, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: s * 0.01, height: -s * 0.018), blur: s * 0.04, color: NSColor.black.withAlphaComponent(0.28).cgColor)
    ctx.addPath(phonePath)
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.96).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Inner phone screen cutout (deep navy-blue glass)
    let bezel = s * 0.022
    let screenRect = phoneRect.insetBy(dx: bezel, dy: bezel * 1.15)
    let screenRadius = max(2.0, phoneRadius - bezel * 0.75)
    let screenPath = CGPath(roundedRect: screenRect, cornerWidth: screenRadius, cornerHeight: screenRadius, transform: nil)

    ctx.saveGState()
    ctx.addPath(screenPath)
    ctx.clip()
    let scrColors = [
        NSColor(calibratedRed: 0.07, green: 0.13, blue: 0.30, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.11, green: 0.25, blue: 0.54, alpha: 1.0).cgColor
    ] as CFArray
    if let scrGrad = CGGradient(colorsSpace: colorSpace, colors: scrColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            scrGrad,
            start: CGPoint(x: screenRect.minX, y: screenRect.minY),
            end: CGPoint(x: screenRect.maxX, y: screenRect.maxY),
            options: []
        )
    }

    // Mini 2x2 app icon tiles inside the phone screen
    let tileSize = screenRect.width * 0.31
    let tileGap = screenRect.width * 0.10
    let gridW = tileSize * 2 + tileGap
    let startX = screenRect.midX - gridW / 2
    let startY = screenRect.midY - tileSize * 0.15
    let tilePalette: [NSColor] = [
        NSColor(calibratedRed: 0.18, green: 0.80, blue: 0.44, alpha: 1.0),
        NSColor(calibratedRed: 0.98, green: 0.44, blue: 0.54, alpha: 1.0),
        NSColor(calibratedRed: 0.26, green: 0.62, blue: 0.98, alpha: 1.0),
        NSColor(calibratedRed: 0.99, green: 0.72, blue: 0.22, alpha: 1.0)
    ]
    for row in 0..<2 {
        for col in 0..<2 {
            let idx = row * 2 + col
            let tx = startX + CGFloat(col) * (tileSize + tileGap)
            let ty = startY - CGFloat(row) * (tileSize + tileGap)
            let tr = CGRect(x: tx, y: ty, width: tileSize, height: tileSize)
            ctx.setFillColor(tilePalette[idx].cgColor)
            ctx.addPath(CGPath(roundedRect: tr, cornerWidth: tileSize * 0.26, cornerHeight: tileSize * 0.26, transform: nil))
            ctx.fillPath()
        }
    }

    // Top punch-hole camera dot on phone screen
    let camR = max(1.0, s * 0.010)
    ctx.setFillColor(NSColor.black.withAlphaComponent(0.65).cgColor)
    ctx.fillEllipse(in: CGRect(x: screenRect.midX - camR, y: screenRect.maxY - s * 0.032, width: camR * 2, height: camR * 2))

    // Bottom home indicator bar on phone screen
    let homeW = screenRect.width * 0.38
    let homeH = max(1.0, s * 0.008)
    let homeRect = CGRect(x: screenRect.midX - homeW / 2, y: screenRect.minY + s * 0.018, width: homeW, height: homeH)
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.75).cgColor)
    ctx.addPath(CGPath(roundedRect: homeRect, cornerWidth: homeH / 2, cornerHeight: homeH / 2, transform: nil))
    ctx.fillPath()
    ctx.restoreGState()

    // Connected green status badge on phone top-right corner
    let badgeR = s * 0.044
    let badgeCenter = CGPoint(x: phoneRect.maxX - s * 0.006, y: phoneRect.maxY - s * 0.006)
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fillEllipse(in: CGRect(
        x: badgeCenter.x - badgeR * 1.28,
        y: badgeCenter.y - badgeR * 1.28,
        width: badgeR * 2.56,
        height: badgeR * 2.56
    ))
    ctx.setFillColor(NSColor(calibratedRed: 0.16, green: 0.82, blue: 0.42, alpha: 1.0).cgColor)
    ctx.fillEllipse(in: CGRect(
        x: badgeCenter.x - badgeR,
        y: badgeCenter.y - badgeR,
        width: badgeR * 2,
        height: badgeR * 2
    ))

    // Subtle glossy inner rim on squircle
    ctx.addPath(cardPath)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.28).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.008))
    ctx.strokePath()

    ctx.restoreGState()

    guard let cgImage = ctx.makeImage() else { return nil }
    let mutableData = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil) else {
        return nil
    }
    CGImageDestinationAddImage(dest, cgImage, nil)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return mutableData as Data
}

// Standard Apple ICNS PNG chunks (covers 16x16 through 512x512@2x Retina)
let icnsEntries: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("icp6", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1024),
    ("ic11", 32),
    ("ic12", 64),
    ("ic13", 256),
    ("ic14", 512)
]

var renderedBySize: [Int: Data] = [:]
var body = Data()

func appendBE32(_ data: inout Data, _ value: UInt32) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

for (osType, px) in icnsEntries {
    let pngData: Data
    if let cached = renderedBySize[px] {
        pngData = cached
    } else {
        guard let d = renderIcon(pixelSize: px) else {
            fputs("Failed to render \(px)px icon\n", stderr)
            exit(1)
        }
        renderedBySize[px] = d
        pngData = d
    }
    body.append(contentsOf: osType.utf8)
    appendBE32(&body, UInt32(8 + pngData.count))
    body.append(pngData)
}

var icns = Data()
icns.append(contentsOf: "icns".utf8)
appendBE32(&icns, UInt32(8 + body.count))
icns.append(body)

try icns.write(to: icnsURL, options: .atomic)
print("✓ Generated \(icnsURL.path) (\(icns.count) bytes)")
