#!/usr/bin/env swift
import AppKit

/// Тёмный фон DMG в стиле Dictr (#262626), окно 660×400.
/// Без подложек под иконками — иначе Finder обрезает подписи.
let outPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "Resources/dmg/background.png"

let w: CGFloat = 660
let h: CGFloat = 400
let size = NSSize(width: w, height: h)
let img = NSImage(size: size)

img.lockFocusFlipped(true)

NSColor(srgbRed: 0x26 / 255, green: 0x26 / 255, blue: 0x26 / 255, alpha: 1).setFill()
NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()

if let ctx = NSGraphicsContext.current?.cgContext {
    let colors = [
        NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.05).cgColor,
        NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0).cgColor,
    ] as CFArray
    let locs: [CGFloat] = [0, 1]
    if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locs) {
        ctx.drawRadialGradient(
            gradient,
            startCenter: CGPoint(x: w * 0.5, y: h * 0.48),
            startRadius: 0,
            endCenter: CGPoint(x: w * 0.5, y: h * 0.48),
            endRadius: w * 0.38,
            options: []
        )
    }
}

let muted = NSColor(srgbRed: 0x8A / 255, green: 0x8A / 255, blue: 0x8A / 255, alpha: 1)

// Стрелка между иконками (координаты как --icon / --app-drop-link в package-dmg.sh).
let arrowY: CGFloat = 148
muted.withAlphaComponent(0.55).setStroke()
let line = NSBezierPath()
line.lineWidth = 2.5
line.lineCapStyle = .round
line.move(to: NSPoint(x: 248, y: arrowY))
line.line(to: NSPoint(x: 402, y: arrowY))
line.stroke()

let head = NSBezierPath()
head.move(to: NSPoint(x: 414, y: arrowY))
head.line(to: NSPoint(x: 400, y: arrowY - 9))
head.line(to: NSPoint(x: 400, y: arrowY + 9))
head.close()
muted.withAlphaComponent(0.55).setFill()
head.fill()

("Dictr" as NSString).draw(
    at: NSPoint(x: 36, y: 24),
    withAttributes: [
        .font: NSFont.systemFont(ofSize: 28, weight: .bold),
        .foregroundColor: NSColor.white,
    ]
)

("Перетащите Dictr в папку «Программы»" as NSString).draw(
    at: NSPoint(x: 36, y: 58),
    withAttributes: [
        .font: NSFont.systemFont(ofSize: 13, weight: .medium),
        .foregroundColor: muted,
    ]
)

("⌥  ·  локальная диктовка для Mac" as NSString).draw(
    at: NSPoint(x: 36, y: h - 32),
    withAttributes: [
        .font: NSFont.systemFont(ofSize: 12, weight: .medium),
        .foregroundColor: muted.withAlphaComponent(0.9),
    ]
)

img.unlockFocus()

guard
    let tiff = img.tiffRepresentation,
    let rep = NSBitmapImageRep(data: tiff),
    let png = rep.representation(using: .png, properties: [:])
else {
    fputs("make-dmg-background: encode failed\n", stderr)
    exit(1)
}

let url = URL(fileURLWithPath: outPath)
try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(),
    withIntermediateDirectories: true
)
try png.write(to: url)
print("==> DMG background: \(url.path) (\(png.count) bytes)")
