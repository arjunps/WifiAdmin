// Draws the Wifi Admin app icon (1024×1024 PNG). Usage: swift make_icon.swift out.png
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// macOS icon grid: 824pt rounded square centred in 1024, with a soft drop shadow.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
ctx.addPath(tilePath)
ctx.setFillColor(NSColor(red: 0.07, green: 0.09, blue: 0.16, alpha: 1).cgColor)
ctx.fillPath()
ctx.restoreGState()

// Background: deep navy to blue, top-down.
ctx.saveGState()
ctx.addPath(tilePath)
ctx.clip()
let space = CGColorSpaceCreateDeviceRGB()
let bg = CGGradient(colorsSpace: space, colors: [
    NSColor(red: 0.10, green: 0.42, blue: 0.98, alpha: 1).cgColor,
    NSColor(red: 0.05, green: 0.13, blue: 0.36, alpha: 1).cgColor,
] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

// Soft radar rings behind the glyph.
let center = CGPoint(x: 512, y: 330)
for (i, r) in [250.0, 390.0, 530.0].enumerated() {
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.07 - Double(i) * 0.015).cgColor)
    ctx.setLineWidth(3)
    ctx.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
    ctx.strokePath()
}

// Top highlight for depth.
let shine = CGGradient(colorsSpace: space, colors: [
    NSColor.white.withAlphaComponent(0.18).cgColor, NSColor.white.withAlphaComponent(0).cgColor,
] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(shine, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 620), options: [])

// Wi‑Fi arcs (white), opening upward from the dot.
ctx.setLineCap(.round)
ctx.setStrokeColor(NSColor.white.cgColor)
let arcs: [(CGFloat, CGFloat)] = [(150, 64), (285, 64), (420, 64)]
for (radius, width) in arcs {
    ctx.setLineWidth(width)
    ctx.addArc(center: center, radius: radius, startAngle: .pi * 0.25, endAngle: .pi * 0.75, clockwise: false)
    ctx.strokePath()
}

// Status dot: green with a glow ring — "everything's healthy".
ctx.setShadow(offset: .zero, blur: 40, color: NSColor(red: 0.19, green: 0.82, blue: 0.35, alpha: 0.9).cgColor)
ctx.setFillColor(NSColor(red: 0.19, green: 0.82, blue: 0.35, alpha: 1).cgColor)
ctx.addEllipse(in: CGRect(x: center.x - 56, y: center.y - 56, width: 112, height: 112))
ctx.fillPath()
ctx.setShadow(offset: .zero, blur: 0, color: nil)
ctx.setStrokeColor(NSColor(red: 0.19, green: 0.82, blue: 0.35, alpha: 0.35).cgColor)
ctx.setLineWidth(10)
ctx.addEllipse(in: CGRect(x: center.x - 88, y: center.y - 88, width: 176, height: 176))
ctx.strokePath()
ctx.restoreGState()

// Thin inner border.
ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 184, cornerHeight: 184, transform: nil))
ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
ctx.setLineWidth(3)
ctx.strokePath()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
