#!/usr/bin/env swift
import AppKit
import Foundation

// Generates a crisp macOS .iconset with warm alabaster squircle and dark minimal equalizer bars.
guard CommandLine.arguments.count > 1 else {
    fputs("Usage: generate_icon.swift <output_iconset_dir>\n", stderr)
    exit(1)
}

let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

let entries: [(name: String, px: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

func renderIcon(size px: Int) -> Data? {
    let s = CGFloat(px)
    guard
        let rep = NSBitmapImageRep(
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
        )
    else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // macOS standard icon inset (~9.7%)
    let inset = s * 0.095
    let cardRect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = cardRect.width * 0.225
    let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: cornerRadius, yRadius: cornerRadius)

    // Subtle soft shadow
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(calibratedWhite: 0, alpha: 0.16)
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.015)
    shadow.shadowBlurRadius = s * 0.03
    shadow.set()

    // Warm ivory gradient background
    let topColor = NSColor(calibratedRed: 0.992, green: 0.988, blue: 0.976, alpha: 1.0)
    let bottomColor = NSColor(calibratedRed: 0.945, green: 0.937, blue: 0.914, alpha: 1.0)
    let gradient = NSGradient(starting: topColor, ending: bottomColor)
    gradient?.draw(in: cardPath, angle: -90)

    NSShadow().set()

    // Crisp hairline border
    NSColor(calibratedRed: 0.86, green: 0.85, blue: 0.82, alpha: 1.0).setStroke()
    cardPath.lineWidth = max(1.0, s * 0.008)
    cardPath.stroke()

    // 5-bar waveform mark in deep warm charcoal (with subtle lavender center accent on middle-right bar)
    let ratios: [CGFloat] = [0.24, 0.44, 0.20, 0.48, 0.30]
    let barWidth = cardRect.width * 0.072
    let gap = cardRect.width * 0.062
    let totalW = CGFloat(ratios.count) * barWidth + CGFloat(ratios.count - 1) * gap
    let startX = cardRect.midX - totalW / 2.0

    for (idx, ratio) in ratios.enumerated() {
        let barH = cardRect.height * ratio
        let x = startX + CGFloat(idx) * (barWidth + gap)
        let y = cardRect.midY - barH / 2.0
        let barRect = NSRect(x: x, y: y, width: barWidth, height: barH)
        let barPath = NSBezierPath(roundedRect: barRect, xRadius: barWidth / 2.0, yRadius: barWidth / 2.0)

        if idx == 3 {
            NSColor(calibratedRed: 0.427, green: 0.329, blue: 0.808, alpha: 1.0).setFill()
        } else {
            NSColor(calibratedRed: 0.118, green: 0.114, blue: 0.106, alpha: 1.0).setFill()
        }
        barPath.fill()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

for entry in entries {
    if let data = renderIcon(size: entry.px) {
        try data.write(to: outputDir.appendingPathComponent(entry.name))
    }
}
print("Generated iconset at \(outputDir.path)")
