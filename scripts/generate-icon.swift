#!/usr/bin/env swift
//
// generate-icon.swift — draws the 1024×1024 SnapSpot Booth app icon (standalone S viewfinder mark
// centered on Studio Obsidian #141418 with clear space) into
// PhotoboothPOC/Assets.xcassets/AppIcon.appiconset.
//
// The PNG is written without an alpha channel: App Store Connect rejects icons that have one.
//
// Run from anywhere:  swift scripts/generate-icon.swift

import AppKit
import ImageIO
import UniformTypeIdentifiers

let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let markURL = repoRoot.appendingPathComponent("PhotoboothPOC/Assets.xcassets/SnapSpotMarkDark.imageset/SnapSpotMarkDark.png")
let iconSet = repoRoot.appendingPathComponent("PhotoboothPOC/Assets.xcassets/AppIcon.appiconset")
let fm = FileManager.default
try fm.createDirectory(at: iconSet, withIntermediateDirectories: true)

guard let src = CGImageSourceCreateWithURL(markURL as CFURL, nil),
      let markImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
    fatalError("Missing SnapSpotMarkDark asset at \(markURL.path)")
}

let size = 1024
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: srgb, components: [
        CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, a,
    ])!
}

let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let s = CGFloat(size)

// Flat Studio Obsidian (#141418) ground — zero drop shadows, zero 3D bevels.
ctx.setFillColor(color(0x141418))
ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))

// Center the standalone S viewfinder mark at 64% of the icon canvas for balanced clear space.
let maxSide = s * 0.64
let aspect = CGFloat(markImage.width) / CGFloat(markImage.height)
let drawW = aspect >= 1 ? maxSide : maxSide * aspect
let drawH = aspect >= 1 ? maxSide / aspect : maxSide
let drawRect = CGRect(x: (s - drawW) / 2, y: (s - drawH) / 2, width: drawW, height: drawH)
ctx.interpolationQuality = .high
ctx.draw(markImage, in: drawRect)

let image = ctx.makeImage()!
let out = iconSet.appendingPathComponent("icon-1024.png")
let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(out.path)") }

let contents = """
{
  "images" : [
    { "filename" : "icon-1024.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}

"""
try contents.write(to: iconSet.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("Wrote \(out.path)")
