#!/usr/bin/env swift
// Draws the Meeting Memory app icon (Mac and iPhone) and writes the asset catalogs' AppIcon sets.
// Usage: swift Scripts/make-icon.swift
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let macSet = root.appendingPathComponent("MeetingMemoryMac/Resources/Assets.xcassets/AppIcon.appiconset")
let iosSet = root.appendingPathComponent("MeetingMemoryiOS/Resources/Assets.xcassets/AppIcon.appiconset")
let docsIcon = root.appendingPathComponent("docs/assets/icon.png")

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

/// Draws the artwork into a square context of `size` points. `inset` leaves the macOS icon margin.
func drawIcon(size: CGFloat, macStyle: Bool) -> CGImage {
    let pixels = Int(size)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setShouldAntialias(true)
    context.interpolationQuality = .high
    let scale = size / 1024
    context.scaleBy(x: scale, y: scale)

    // Body: macOS uses the 824 pt rounded-rect grid with a soft shadow; iOS fills the square (the system masks it).
    let body: CGRect = macStyle ? CGRect(x: 100, y: 100, width: 824, height: 824) : CGRect(x: 0, y: 0, width: 1024, height: 1024)
    let radius: CGFloat = macStyle ? 186 : 0
    let bodyPath = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

    if macStyle {
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: color(0x000000, 0.32))
        context.addPath(bodyPath)
        context.setFillColor(color(0x2B1F8F))
        context.fillPath()
        context.restoreGState()
    }

    context.saveGState()
    context.addPath(bodyPath)
    context.clip()
    let gradient = CGGradient(colorsSpace: space, colors: [color(0x2E2AA8), color(0x5B3FE0), color(0x8E5CF7)] as CFArray, locations: [0, 0.55, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: body.minX, y: body.minY), end: CGPoint(x: body.maxX, y: body.maxY), options: [])
    // Soft highlight at the top.
    let glow = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.22), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    context.drawRadialGradient(glow, startCenter: CGPoint(x: body.midX, y: body.maxY), startRadius: 0,
                               endCenter: CGPoint(x: body.midX, y: body.maxY), endRadius: body.width * 0.75, options: [])
    context.restoreGState()

    // Waveform: seven rounded bars.
    let heights: [CGFloat] = [0.26, 0.48, 0.74, 1.0, 0.66, 0.42, 0.24]
    let barWidth: CGFloat = 54
    let gap: CGFloat = 30
    let total = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * gap
    let maxHeight: CGFloat = 430
    let centerY: CGFloat = body.midY - 16
    var x = body.midX - total / 2
    context.setFillColor(color(0xFFFFFF))
    for height in heights {
        let barHeight = max(barWidth, maxHeight * height)
        let rect = CGRect(x: x, y: centerY - barHeight / 2, width: barWidth, height: barHeight)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil))
        x += barWidth + gap
    }
    context.fillPath()

    // Memory spark: amber dot with a halo, upper right.
    let spark = CGPoint(x: body.midX + total / 2 + 8, y: centerY + maxHeight / 2 + 36)
    context.setFillColor(color(0xFFC247, 0.28))
    context.fillEllipse(in: CGRect(x: spark.x - 52, y: spark.y - 52, width: 104, height: 104))
    context.setFillColor(color(0xFFC247))
    context.fillEllipse(in: CGRect(x: spark.x - 34, y: spark.y - 34, width: 68, height: 68))

    return context.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "icon", code: 1)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw NSError(domain: "icon", code: 2) }
}

// macOS: 16–512 pt at 1x and 2x.
var macImages: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "mac-\(points)@\(scale)x.png"
        try writePNG(drawIcon(size: CGFloat(points * scale), macStyle: true), to: macSet.appendingPathComponent(name))
        macImages.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let macContents: [String: Any] = ["images": macImages, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: macContents, options: [.prettyPrinted, .sortedKeys])
    .write(to: macSet.appendingPathComponent("Contents.json"))

// iOS: a single 1024 pt universal icon, opaque.
try writePNG(drawIcon(size: 1024, macStyle: false), to: iosSet.appendingPathComponent("ios-1024.png"))
let iosContents: [String: Any] = [
    "images": [["idiom": "universal", "platform": "ios", "size": "1024x1024", "filename": "ios-1024.png"]],
    "info": ["author": "xcode", "version": 1],
]
try JSONSerialization.data(withJSONObject: iosContents, options: [.prettyPrinted, .sortedKeys])
    .write(to: iosSet.appendingPathComponent("Contents.json"))

// Website icon.
try writePNG(drawIcon(size: 512, macStyle: true), to: docsIcon)
print("Icons written.")
