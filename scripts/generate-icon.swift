import AppKit
import Foundation

let canvasSize = 1024

func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(
        calibratedRed: CGFloat((hex >> 16) & 0xff) / 255,
        green: CGFloat((hex >> 8) & 0xff) / 255,
        blue: CGFloat(hex & 0xff) / 255,
        alpha: alpha
    )
}

func roundedRect(_ rect: NSRect, radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
}

guard CommandLine.arguments.count == 2 else {
    fputs("usage: generate-icon.swift OUTPUT.png\n", stderr)
    exit(2)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: canvasSize,
    pixelsHigh: canvasSize,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

guard let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else {
    fputs("unable to create graphics context\n", stderr)
    exit(1)
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = graphics
graphics.cgContext.setShouldAntialias(true)
graphics.cgContext.clear(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))

// Main macOS-style tile.
let tile = roundedRect(NSRect(x: 72, y: 72, width: 880, height: 880), radius: 206)
let tileShadow = NSShadow()
tileShadow.shadowColor = color(0x000000, alpha: 0.32)
tileShadow.shadowBlurRadius = 38
tileShadow.shadowOffset = NSSize(width: 0, height: -18)
tileShadow.set()
NSGradient(colors: [color(0x263039), color(0x151A20)])!.draw(in: tile, angle: -72)

NSGraphicsContext.restoreGraphicsState()
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = graphics

color(0xFFFFFF, alpha: 0.12).setStroke()
tile.lineWidth = 5
tile.stroke()

// Display body, screen, and stand.
let monitor = roundedRect(NSRect(x: 158, y: 304, width: 708, height: 474), radius: 76)
let monitorShadow = NSShadow()
monitorShadow.shadowColor = color(0x000000, alpha: 0.28)
monitorShadow.shadowBlurRadius = 28
monitorShadow.shadowOffset = NSSize(width: 0, height: -12)
monitorShadow.set()
color(0xF5F2EA).setFill()
monitor.fill()

NSGraphicsContext.restoreGraphicsState()
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = graphics

let screenRect = NSRect(x: 205, y: 372, width: 614, height: 353)
let screen = roundedRect(screenRect, radius: 42)
NSGradient(colors: [color(0x22B8A9), color(0x117A76)])!.draw(in: screen, angle: -55)

let stand = roundedRect(NSRect(x: 467, y: 224, width: 90, height: 92), radius: 28)
color(0xD8D6CF).setFill()
stand.fill()
let standBase = roundedRect(NSRect(x: 342, y: 177, width: 340, height: 66), radius: 33)
color(0xF5F2EA).setFill()
standBase.fill()

// Crescent moon cut with an even-odd path so the screen remains visible through it.
let moonPath = CGMutablePath()
moonPath.addEllipse(in: CGRect(x: 575, y: 494, width: 176, height: 176))
moonPath.addEllipse(in: CGRect(x: 649, y: 557, width: 142, height: 142))
graphics.cgContext.addPath(moonPath)
graphics.cgContext.setFillColor(color(0xFFD166).cgColor)
graphics.cgContext.drawPath(using: .eoFill)

for star in [
    NSRect(x: 321, y: 592, width: 30, height: 30),
    NSRect(x: 423, y: 643, width: 18, height: 18),
    NSRect(x: 382, y: 500, width: 22, height: 22)
] {
    color(0xEAFBF8, alpha: 0.92).setFill()
    NSBezierPath(ovalIn: star).fill()
}

// Lock badge remains legible when the icon is reduced to Finder and Dock sizes.
let badge = roundedRect(NSRect(x: 647, y: 142, width: 258, height: 258), radius: 70)
let badgeShadow = NSShadow()
badgeShadow.shadowColor = color(0x000000, alpha: 0.34)
badgeShadow.shadowBlurRadius = 24
badgeShadow.shadowOffset = NSSize(width: 0, height: -9)
badgeShadow.set()
color(0x2EA66E).setFill()
badge.fill()

NSGraphicsContext.restoreGraphicsState()
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = graphics

color(0xF5F2EA, alpha: 0.96).setStroke()
badge.lineWidth = 9
badge.stroke()

let shackle = roundedRect(NSRect(x: 706, y: 267, width: 140, height: 119), radius: 63)
color(0xFFFFFF).setStroke()
shackle.lineWidth = 30
shackle.stroke()

let lockBody = roundedRect(NSRect(x: 690, y: 190, width: 172, height: 130), radius: 31)
color(0xFFFFFF).setFill()
lockBody.fill()

color(0x23865A).setFill()
NSBezierPath(ovalIn: NSRect(x: 760, y: 249, width: 32, height: 32)).fill()
let keyStem = roundedRect(NSRect(x: 770, y: 216, width: 12, height: 42), radius: 6)
keyStem.fill()

NSGraphicsContext.restoreGraphicsState()

guard let data = bitmap.representation(using: .png, properties: [.compressionFactor: 1]) else {
    fputs("unable to encode PNG\n", stderr)
    exit(1)
}

try FileManager.default.createDirectory(
    at: outputURL.deletingLastPathComponent(),
    withIntermediateDirectories: true
)
try data.write(to: outputURL, options: .atomic)
print("Generated \(outputURL.path) (\(canvasSize)x\(canvasSize))")
