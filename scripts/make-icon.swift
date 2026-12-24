#!/usr/bin/env swift
//
// make-icon.swift — render the app icon at every macOS size, and at the one size iOS needs.
//
// Draws a compass card, the instrument a ship's binnacle holds: a ring, eight points, and a
// north point in orange. Pure CoreGraphics drawing, no assets. The Makefile runs
// `iconutil -c icns build/AppIcon.iconset` on the PNGs.

import AppKit

let iconsetDir = "build/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: iconsetDir, withIntermediateDirectories: true)

// (filename, pixel dimension) — the set iconutil expects.
let variants: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]

/// Draws the icon into `ctx`. For macOS, it draws a rounded tile with space around it. iOS rounds
/// the corners itself, so pass `fillsSquare` to fill the whole square.
func draw(into ctx: CGContext, size s: CGFloat, fillsSquare: Bool) {
    let inset = fillsSquare ? 0 : s * 0.06
    let tile = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let corner = fillsSquare ? 0 : s * 0.22
    let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [CGColor(red: 0.13, green: 0.36, blue: 0.52, alpha: 1), CGColor(red: 0.05, green: 0.13, blue: 0.24, alpha: 1)] as CFArray,
        locations: [0, 1])!
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: tile, cornerWidth: corner, cornerHeight: corner, transform: nil))
    ctx.clip()
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: s), end: .zero, options: [])
    ctx.restoreGState()

    let center = CGPoint(x: tile.midX, y: tile.midY)
    let radius = tile.width * 0.36
    let white = CGColor(red: 1, green: 1, blue: 1, alpha: 0.96)
    let orange = CGColor(red: 1.0, green: 0.62, blue: 0.26, alpha: 1)

    ctx.setStrokeColor(white)
    ctx.setLineWidth(tile.width * 0.035)
    ctx.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))

    // Eight points: the four cardinal ones are long, the others short. North is orange.
    for index in 0..<8 {
        let angle = CGFloat.pi / 2 - CGFloat(index) * .pi / 4
        let length = radius * (index % 2 == 0 ? 0.86 : 0.48)
        let half = radius * (index % 2 == 0 ? 0.16 : 0.11)
        let tip = CGPoint(x: center.x + cos(angle) * length, y: center.y + sin(angle) * length)
        let left = CGPoint(x: center.x + cos(angle + .pi / 2) * half, y: center.y + sin(angle + .pi / 2) * half)
        let right = CGPoint(x: center.x + cos(angle - .pi / 2) * half, y: center.y + sin(angle - .pi / 2) * half)
        ctx.setFillColor(index == 0 ? orange : white)
        ctx.move(to: tip)
        ctx.addLine(to: left)
        ctx.addLine(to: right)
        ctx.closePath()
        ctx.fillPath()
    }
}

let files = variants.map { (path: "\(iconsetDir)/\($0.0)", pixels: $0.1, fillsSquare: false) }
    + [(path: "Mobile/App/Assets.xcassets/AppIcon.appiconset/icon.png", pixels: 1024, fillsSquare: true)]

for (path, pixels, fillsSquare) in files {
    let size = CGFloat(pixels)
    guard let ctx = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        // The App Store rejects an iOS icon that has an alpha channel.
        bitmapInfo: (fillsSquare ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue),
        let _ = Optional(draw(into: ctx, size: size, fillsSquare: fillsSquare)),
        let image = ctx.makeImage(),
        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else {
        FileHandle.standardError.write(Data("could not render \(path)\n".utf8))
        exit(1)
    }
    do {
        try png.write(to: URL(fileURLWithPath: path))
    } catch {
        FileHandle.standardError.write(Data("could not write \(path): \(error)\n".utf8))
        exit(1)
    }
}
