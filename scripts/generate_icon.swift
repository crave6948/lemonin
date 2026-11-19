#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// scripts/generate_icon.swift
// Generates native macOS AppIcon.icns for lemonin using CoreGraphics and iconutil.

func renderMasterIcon(size: CGFloat = 1024) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()

    guard let ctx = NSGraphicsContext.current?.cgContext else {
        image.unlockFocus()
        return image
    }

    ctx.saveGState()

    // Dimensions
    let rect = CGRect(x: 0, y: 0, width: size, height: size)

    // 1. App Icon Squircle Container (macOS Big Sur style squircle)
    // Inset container slightly for system shadow / margins (inset by ~80px at 1024x1024)
    let containerInset: CGFloat = size * (80.0 / 1024.0)
    let containerRect = rect.insetBy(dx: containerInset, dy: containerInset)
    let cornerRadius: CGFloat = containerRect.width * 0.224 // macOS standard squircle curvature

    let squirclePath = CGPath(roundedRect: containerRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.02), blur: size * 0.05, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.22))
    ctx.addPath(squirclePath)
    ctx.setFillColor(CGColor(red: 1.0, green: 0.98, blue: 0.92, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to container squircle for background gradient
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    // Container Background Gradient: warm cream to soft sunny glow
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        CGColor(red: 1.0, green: 0.99, blue: 0.95, alpha: 1.0),
        CGColor(red: 1.0, green: 0.94, blue: 0.82, alpha: 1.0)
    ] as CFArray
    let bgLocations: [CGFloat] = [0.0, 1.0]
    if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: bgLocations) {
        ctx.drawLinearGradient(bgGradient, start: CGPoint(x: containerRect.midX, y: containerRect.maxY), end: CGPoint(x: containerRect.midX, y: containerRect.minY), options: [])
    }

    // Subtle container border
    ctx.addPath(squirclePath)
    ctx.setLineWidth(size * (2.0 / 1024.0))
    ctx.setStrokeColor(CGColor(red: 0.9, green: 0.85, blue: 0.7, alpha: 0.6))
    ctx.strokePath()

    ctx.restoreGState() // unclip container

    // 2. Draw Lemon Slice & Leaves
    // Center point of the lemon
    let center = CGPoint(x: containerRect.midX, y: containerRect.midY - (size * 0.015))
    let lemonRadius: CGFloat = containerRect.width * 0.36

    ctx.saveGState()
    // Tilt lemon slightly for dynamic cheerful look (-12 degrees)
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: -12.0 * .pi / 180.0)

    // --- Draw Fresh Green Leaf ---
    let leafLength: CGFloat = lemonRadius * 0.72
    let leafWidth: CGFloat = lemonRadius * 0.36
    let leafOrigin = CGPoint(x: lemonRadius * 0.45, y: lemonRadius * 0.65)

    ctx.saveGState()
    ctx.translateBy(x: leafOrigin.x, y: leafOrigin.y)
    ctx.rotate(by: 35.0 * .pi / 180.0)

    let leafPath = CGMutablePath()
    leafPath.move(to: .zero)
    leafPath.addQuadCurve(to: CGPoint(x: leafLength, y: 0), control: CGPoint(x: leafLength * 0.5, y: leafWidth))
    leafPath.addQuadCurve(to: .zero, control: CGPoint(x: leafLength * 0.5, y: -leafWidth * 0.5))
    leafPath.closeSubpath()

    // Leaf shadow
    ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.01), blur: size * 0.02, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.15))
    let leafColors = [
        CGColor(red: 0.28, green: 0.72, blue: 0.25, alpha: 1.0),
        CGColor(red: 0.18, green: 0.55, blue: 0.18, alpha: 1.0)
    ] as CFArray
    if let leafGradient = CGGradient(colorsSpace: colorSpace, colors: leafColors, locations: [0.0, 1.0]) {
        ctx.addPath(leafPath)
        ctx.clip()
        ctx.drawLinearGradient(leafGradient, start: CGPoint(x: 0, y: leafWidth * 0.5), end: CGPoint(x: leafLength, y: -leafWidth * 0.5), options: [])
    }
    ctx.restoreGState()

    // --- Outer Lemon Peel (Rich Golden Yellow) ---
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.025), blur: size * 0.04, color: CGColor(red: 0.85, green: 0.6, blue: 0.1, alpha: 0.35))

    let outerCircle = CGMutablePath()
    outerCircle.addArc(center: .zero, radius: lemonRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.addPath(outerCircle)

    let peelColors = [
        CGColor(red: 1.0, green: 0.88, blue: 0.15, alpha: 1.0), // bright lemon yellow
        CGColor(red: 0.96, green: 0.74, blue: 0.08, alpha: 1.0)  // warm golden orange-yellow
    ] as CFArray
    if let peelGrad = CGGradient(colorsSpace: colorSpace, colors: peelColors, locations: [0.0, 1.0]) {
        ctx.clip()
        ctx.drawLinearGradient(peelGrad, start: CGPoint(x: 0, y: lemonRadius), end: CGPoint(x: 0, y: -lemonRadius), options: [])
    }
    ctx.restoreGState()

    // --- White Inner Pith Ring ---
    let pithRadius: CGFloat = lemonRadius * 0.90
    ctx.saveGState()
    let pithCircle = CGMutablePath()
    pithCircle.addArc(center: .zero, radius: pithRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.addPath(pithCircle)
    ctx.setFillColor(CGColor(red: 1.0, green: 0.99, blue: 0.95, alpha: 0.96))
    ctx.fillPath()
    ctx.restoreGState()

    // --- Citrus Pulp Segments (8 Slices) ---
    let segmentCount = 8
    let segmentOuterRadius: CGFloat = pithRadius * 0.92
    let segmentInnerRadius: CGFloat = lemonRadius * 0.14
    let anglePerSlice = (2.0 * CGFloat.pi) / CGFloat(segmentCount)
    let sliceGapAngle: CGFloat = 0.07 // gap in radians

    for i in 0..<segmentCount {
        let startAngle = CGFloat(i) * anglePerSlice + (sliceGapAngle / 2.0)
        let endAngle = CGFloat(i + 1) * anglePerSlice - (sliceGapAngle / 2.0)

        let segmentPath = CGMutablePath()
        // Outer arc
        segmentPath.addArc(center: .zero, radius: segmentOuterRadius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        // Inner arc
        segmentPath.addArc(center: .zero, radius: segmentInnerRadius, startAngle: endAngle, endAngle: startAngle, clockwise: true)
        segmentPath.closeSubpath()

        ctx.saveGState()
        ctx.addPath(segmentPath)

        // Segment gradient: juicy vibrant yellow
        let pulpColors = [
            CGColor(red: 1.0, green: 0.86, blue: 0.12, alpha: 1.0),
            CGColor(red: 1.0, green: 0.77, blue: 0.05, alpha: 1.0)
        ] as CFArray
        if let pulpGrad = CGGradient(colorsSpace: colorSpace, colors: pulpColors, locations: [0.0, 1.0]) {
            ctx.clip()
            let midAngle = (startAngle + endAngle) / 2.0
            let startPt = CGPoint(x: segmentInnerRadius * cos(midAngle), y: segmentInnerRadius * sin(midAngle))
            let endPt = CGPoint(x: segmentOuterRadius * cos(midAngle), y: segmentOuterRadius * sin(midAngle))
            ctx.drawLinearGradient(pulpGrad, start: startPt, end: endPt, options: [])
        }
        ctx.restoreGState()
    }

    // --- Center Pith Core ---
    ctx.saveGState()
    let corePath = CGMutablePath()
    corePath.addArc(center: .zero, radius: segmentInnerRadius * 0.95, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.addPath(corePath)
    ctx.setFillColor(CGColor(red: 1.0, green: 0.99, blue: 0.95, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // --- Subtle Citrus Pip / Center Dot ---
    ctx.saveGState()
    let pipPath = CGMutablePath()
    pipPath.addArc(center: .zero, radius: segmentInnerRadius * 0.28, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.addPath(pipPath)
    ctx.setFillColor(CGColor(red: 0.95, green: 0.82, blue: 0.35, alpha: 0.8))
    ctx.fillPath()
    ctx.restoreGState()

    // --- Top Highlight Shine across Lemon Slice ---
    ctx.saveGState()
    let shinePath = CGMutablePath()
    shinePath.addEllipse(in: CGRect(x: -lemonRadius * 0.7, y: lemonRadius * 0.2, width: lemonRadius * 1.4, height: lemonRadius * 0.5))
    ctx.addPath(shinePath)
    ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.18))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.restoreGState() // unrotate lemon

    ctx.restoreGState()
    image.unlockFocus()
    return image
}

func savePNG(image: NSImage, targetSize: Int, fileURL: URL) throws {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: targetSize,
        pixelsHigh: targetSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: targetSize * 4,
        bitsPerPixel: 32
    ) else {
        throw NSError(domain: "ImageGen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create bitmap rep"])
    }

    NSGraphicsContext.saveGraphicsState()
    guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
        NSGraphicsContext.restoreGraphicsState()
        throw NSError(domain: "ImageGen", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create graphics context"])
    }
    NSGraphicsContext.current = context
    context.imageInterpolation = .high

    image.draw(in: NSRect(x: 0, y: 0, width: targetSize, height: targetSize),
               from: NSRect(x: 0, y: 0, width: image.size.width, height: image.size.height),
               operation: .copy,
               fraction: 1.0)

    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "ImageGen", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to create PNG data"])
    }

    try pngData.write(to: fileURL)
}

func main() {
    let scriptDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    let repoRoot = scriptDir.deletingLastPathComponent()
    let resourcesDir = repoRoot.appendingPathComponent("Resources")
    let outputICNS = resourcesDir.appendingPathComponent("AppIcon.icns")
    let iconsetDir = repoRoot.appendingPathComponent("AppIcon.iconset")

    print("🍋 Generating Master 1024x1024 Lemonin Icon...")
    let masterImage = renderMasterIcon(size: 1024)

    do {
        if FileManager.default.fileExists(atPath: iconsetDir.path) {
            try FileManager.default.removeItem(at: iconsetDir)
        }
        try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)

        let sizes: [(filename: String, pixelSize: Int)] = [
            ("icon_16x16.png", 16),
            ("icon_16x16@2x.png", 32),
            ("icon_32x32.png", 32),
            ("icon_32x32@2x.png", 64),
            ("icon_128x128.png", 128),
            ("icon_128x128@2x.png", 256),
            ("icon_256x256.png", 256),
            ("icon_256x256@2x.png", 512),
            ("icon_512x512.png", 512),
            ("icon_512x512@2x.png", 1024)
        ]

        print("🍋 Rendering icon resolutions to \(iconsetDir.lastPathComponent)...")
        for entry in sizes {
            let fileURL = iconsetDir.appendingPathComponent(entry.filename)
            try savePNG(image: masterImage, targetSize: entry.pixelSize, fileURL: fileURL)
        }

        print("🍋 Compiling to AppIcon.icns via iconutil...")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        process.arguments = ["-c", "icns", iconsetDir.path, "-o", outputICNS.path]
        try process.run()
        process.waitUntilExit()

        if process.terminationStatus != 0 {
            fatalError("iconutil failed with code \(process.terminationStatus)")
        }

        // Clean up temporary iconset
        try FileManager.default.removeItem(at: iconsetDir)
        print("✅ Successfully generated: \(outputICNS.path)")
    } catch {
        print("❌ Error generating icon: \(error)")
        exit(1)
    }
}

main()
