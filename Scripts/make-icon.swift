#!/usr/bin/env swift
import AppKit
import CoreGraphics

// Draws Premove's app icon and writes an .icns.
//
// Committed as a renderer rather than as a binary blob so the icon can be
// changed by editing numbers, and so the sizes are generated rather than
// hand-exported and quietly inconsistent.
//
// The motif is the product: windows arranged in a layout, with the one Premove
// just put back picked out in amber. Anything finer than three rectangles is
// mush at 16pt, which is the size that actually has to work.

let outputDirectory = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : FileManager.default.currentDirectoryPath

func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// One window: a body, a title bar, and a hairline so it reads as a window
/// rather than a coloured rectangle.
func drawWindow(_ context: CGContext, _ rect: CGRect, fill: NSColor, bar: NSColor, unit: CGFloat) {
    let radius = 18 * unit
    context.saveGState()
    context.addPath(rounded(rect, radius))
    context.clip()
    context.setFillColor(fill.cgColor)
    context.fill(rect)

    let barHeight = max(rect.height * 0.18, 22 * unit)
    let barRect = CGRect(x: rect.minX, y: rect.maxY - barHeight, width: rect.width, height: barHeight)
    context.setFillColor(bar.cgColor)
    context.fill(barRect)
    context.restoreGState()

    context.addPath(rounded(rect, radius))
    context.setStrokeColor(NSColor(white: 0, alpha: 0.18).cgColor)
    context.setLineWidth(3 * unit)
    context.strokePath()
}

func render(size: Int) -> Data {
    let side = CGFloat(size)
    // Every dimension below is written for a 1024 canvas and scaled once.
    let unit = side / 1024

    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let graphics = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = graphics
    let context = graphics.cgContext

    // macOS supplies its own rounded-rect silhouette; the artwork is inset so
    // it sits correctly next to system icons rather than filling the tile.
    let plate = CGRect(x: 88 * unit, y: 88 * unit, width: 848 * unit, height: 848 * unit)
    context.saveGState()
    context.addPath(rounded(plate, 190 * unit))
    context.clip()
    let space = CGColorSpaceCreateDeviceRGB()
    let gradient = CGGradient(colorsSpace: space,
                              colors: [NSColor(srgbRed: 0.35, green: 0.40, blue: 0.86, alpha: 1).cgColor,
                                       NSColor(srgbRed: 0.13, green: 0.16, blue: 0.38, alpha: 1).cgColor] as CFArray,
                              locations: [0, 1])!
    context.drawLinearGradient(gradient,
                               start: CGPoint(x: plate.minX, y: plate.maxY),
                               end: CGPoint(x: plate.maxX, y: plate.minY),
                               options: [])
    context.restoreGState()

    let white = NSColor(srgbRed: 0.97, green: 0.97, blue: 1.0, alpha: 1)
    let whiteBar = NSColor(srgbRed: 0.80, green: 0.83, blue: 0.95, alpha: 1)
    let amber = NSColor(srgbRed: 1.0, green: 0.72, blue: 0.29, alpha: 1)
    let amberBar = NSColor(srgbRed: 0.93, green: 0.58, blue: 0.14, alpha: 1)

    // A layout: one tall window, two stacked beside it. The amber one is the
    // window that was just put back.
    drawWindow(context, CGRect(x: 170 * unit, y: 250 * unit, width: 380 * unit, height: 524 * unit),
               fill: white, bar: whiteBar, unit: unit)
    drawWindow(context, CGRect(x: 590 * unit, y: 520 * unit, width: 264 * unit, height: 254 * unit),
               fill: amber, bar: amberBar, unit: unit)
    drawWindow(context, CGRect(x: 590 * unit, y: 250 * unit, width: 264 * unit, height: 224 * unit),
               fill: white, bar: whiteBar, unit: unit)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let iconset = URL(fileURLWithPath: outputDirectory).appendingPathComponent("Premove.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

// The names iconutil expects; anything else is silently ignored.
let variants: [(name: String, size: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for variant in variants {
    let data = render(size: variant.size)
    try! data.write(to: iconset.appendingPathComponent("\(variant.name).png"))
}
print("wrote \(variants.count) sizes to \(iconset.path)")
