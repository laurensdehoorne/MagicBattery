// Renders AppIcon.icns: a battery with a sparkle on a rounded-square tile.
// Usage: swift Icon/make_icon.swift   (writes Icon/AppIcon.icns)

import Cocoa

let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024   // design on a 1024 grid

    // Tile: Apple's icon grid leaves a 100pt margin around an 824pt squircle.
    let tile = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185 * s, yRadius: 185 * s)

    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    shadow.shadowBlurRadius = 20 * s
    shadow.shadowOffset = NSSize(width: 0, height: -8 * s)
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    NSColor.black.setFill()
    tilePath.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGradient(colors: [NSColor(srgbRed: 0.33, green: 0.20, blue: 0.78, alpha: 1),
                        NSColor(srgbRed: 0.10, green: 0.45, blue: 0.95, alpha: 1)])!
        .draw(in: tilePath, angle: 60)

    // Battery body
    let body = NSRect(x: 230 * s, y: 370 * s, width: 500 * s, height: 270 * s)
    let bodyPath = NSBezierPath(roundedRect: body, xRadius: 62 * s, yRadius: 62 * s)
    bodyPath.lineWidth = 34 * s
    NSColor.white.setStroke()
    bodyPath.stroke()

    // Terminal nub
    NSColor.white.setFill()
    NSBezierPath(roundedRect: NSRect(x: 752 * s, y: 450 * s, width: 44 * s, height: 110 * s),
                 xRadius: 20 * s, yRadius: 20 * s).fill()

    // Charge level (~75%)
    let inset: CGFloat = 50 * s
    let charge = NSRect(x: body.minX + inset, y: body.minY + inset,
                        width: (body.width - 2 * inset) * 0.75, height: body.height - 2 * inset)
    NSGradient(colors: [NSColor(srgbRed: 0.35, green: 0.95, blue: 0.55, alpha: 1),
                        NSColor(srgbRed: 0.15, green: 0.80, blue: 0.40, alpha: 1)])!
        .draw(in: NSBezierPath(roundedRect: charge, xRadius: 26 * s, yRadius: 26 * s), angle: -90)

    // Sparkle (four-pointed star) at the top-right of the battery
    func sparkle(cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let p = NSBezierPath()
        let w = r * 0.28
        p.move(to: NSPoint(x: cx, y: cy + r))
        p.curve(to: NSPoint(x: cx + r, y: cy), controlPoint1: NSPoint(x: cx + w, y: cy + w), controlPoint2: NSPoint(x: cx + w, y: cy + w))
        p.curve(to: NSPoint(x: cx, y: cy - r), controlPoint1: NSPoint(x: cx + w, y: cy - w), controlPoint2: NSPoint(x: cx + w, y: cy - w))
        p.curve(to: NSPoint(x: cx - r, y: cy), controlPoint1: NSPoint(x: cx - w, y: cy - w), controlPoint2: NSPoint(x: cx - w, y: cy - w))
        p.curve(to: NSPoint(x: cx, y: cy + r), controlPoint1: NSPoint(x: cx - w, y: cy + w), controlPoint2: NSPoint(x: cx - w, y: cy + w))
        p.close()
        NSColor(srgbRed: 1, green: 0.88, blue: 0.35, alpha: 1).setFill()
        p.fill()
    }
    sparkle(cx: 730 * s, cy: 735 * s, r: 105 * s)
    sparkle(cx: 600 * s, cy: 790 * s, r: 48 * s)
    sparkle(cx: 300 * s, cy: 260 * s, r: 40 * s)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try! render(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}

let out = here.appendingPathComponent("AppIcon.icns")
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try! p.run(); p.waitUntilExit()
try! render(1024).write(to: here.appendingPathComponent("AppIcon.png"))
print(p.terminationStatus == 0 ? "Wrote \(out.path)" : "iconutil failed")
