#!/usr/bin/env swift
import AppKit

// Run from the repository root with: swift Scripts/generate-app-icon.swift
let projectRoot = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent()
let resourceDirectory = projectRoot.appendingPathComponent("Resources")
let temporaryDirectory = FileManager.default.temporaryDirectory
  .appendingPathComponent("Winnow-icon-\(UUID().uuidString)")
let iconset = temporaryDirectory.appendingPathComponent("Winnow.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
  NSColor(
    srgbRed: CGFloat((hex >> 16) & 255) / 255,
    green: CGFloat((hex >> 8) & 255) / 255,
    blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func rounded(_ rect: NSRect, radius: CGFloat, fill: NSColor) {
  fill.setFill()
  NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
}

func drawIcon(size: Int) -> Data {
  let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
    bitsPerPixel: 0)!
  let context = NSGraphicsContext(bitmapImageRep: bitmap)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = context
  context.cgContext.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)

  let tile = NSBezierPath(
    roundedRect: NSRect(x: 80, y: 80, width: 864, height: 864),
    xRadius: 194, yRadius: 194)
  NSGraphicsContext.saveGraphicsState()
  let shadow = NSShadow()
  shadow.shadowColor = color(0x071C3B, alpha: 0.24)
  shadow.shadowBlurRadius = 24
  shadow.shadowOffset = NSSize(width: 0, height: -10)
  shadow.set()
  color(0x1467C4).setFill()
  tile.fill()
  NSGraphicsContext.restoreGraphicsState()
  NSGradient(colors: [color(0x124DA9), color(0x087EB5), color(0x34C8C3)])!
    .draw(in: tile, angle: 48)

  // A receding window and a selected window remain legible at Dock sizes.
  rounded(
    NSRect(x: 277, y: 423, width: 508, height: 310), radius: 42,
    fill: color(0xD2FFFF, alpha: 0.48))
  rounded(
    NSRect(x: 296, y: 442, width: 470, height: 231), radius: 25,
    fill: color(0x177CA8, alpha: 0.45))

  NSGraphicsContext.saveGraphicsState()
  shadow.shadowColor = color(0x00356C, alpha: 0.26)
  shadow.shadowBlurRadius = 22
  shadow.shadowOffset = NSSize(width: 0, height: -12)
  shadow.set()
  rounded(
    NSRect(x: 196, y: 296, width: 544, height: 369), radius: 46,
    fill: color(0xF2FFFF))
  NSGraphicsContext.restoreGraphicsState()

  rounded(
    NSRect(x: 220, y: 320, width: 496, height: 262), radius: 25,
    fill: color(0xCAEAF4))
  for x in [241, 277, 313] {
    color(0x398EAD, alpha: 0.65).setFill()
    NSBezierPath(ovalIn: NSRect(x: x, y: 612, width: 16, height: 16)).fill()
  }
  rounded(
    NSRect(x: 259, y: 511, width: 222, height: 20), radius: 10,
    fill: color(0x80B6CD))
  rounded(
    NSRect(x: 259, y: 461, width: 147, height: 20), radius: 10,
    fill: color(0x9AC9DA))

  // A substantial lens silhouette avoids fragile hairlines in the small representations.
  let handle = NSBezierPath()
  handle.move(to: NSPoint(x: 710, y: 302))
  handle.line(to: NSPoint(x: 797, y: 215))
  handle.lineWidth = 65
  handle.lineCapStyle = .round
  color(0x103C6A).setStroke()
  handle.stroke()

  let lens = NSBezierPath(ovalIn: NSRect(x: 498, y: 299, width: 274, height: 274))
  color(0x103C6A).setFill()
  lens.fill()
  let glass = NSBezierPath(ovalIn: NSRect(x: 537, y: 338, width: 196, height: 196))
  NSGradient(starting: color(0xFFFFFF), ending: color(0x83E6E5))!
    .draw(in: glass, angle: -45)

  NSGraphicsContext.restoreGraphicsState()
  return bitmap.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let suffix = scale == 1 ? "" : "@2x"
    let name = "icon_\(points)x\(points)\(suffix).png"
    try drawIcon(size: points * scale).write(to: iconset.appendingPathComponent(name))
  }
}

let iconURL = resourceDirectory.appendingPathComponent("Winnow.icns")
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["--convert", "icns", "--output", iconURL.path, iconset.path]
try process.run()
process.waitUntilExit()
guard process.terminationStatus == 0 else {
  throw NSError(
    domain: "WinnowIconGeneration", code: Int(process.terminationStatus),
    userInfo: [NSLocalizedDescriptionKey: "iconutil failed to generate the app icon"])
}
print("Generated \(iconURL.path)")
