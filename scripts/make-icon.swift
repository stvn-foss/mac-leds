// Renders Resources/AppIcon.icns: three LED meter bars on a dark squircle.
// Run: swift scripts/make-icon.swift (needs iconutil from Command Line Tools).
import AppKit

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // macOS grid: 824/1024 body, 100 px inset, ~185 px corner radius.
    let body = CGRect(x: s * 0.0977, y: s * 0.0977, width: s * 0.8047, height: s * 0.8047)
    let path = CGPath(roundedRect: body, cornerWidth: s * 0.18, cornerHeight: s * 0.18, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.03,
                  color: NSColor.black.withAlphaComponent(0.45).cgColor)
    ctx.addPath(path); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(path); ctx.clip()
    let bg = CGGradient(colorsSpace: nil, colors: [
        NSColor(srgbRed: 0.17, green: 0.19, blue: 0.24, alpha: 1).cgColor,
        NSColor(srgbRed: 0.06, green: 0.07, blue: 0.09, alpha: 1).cgColor] as CFArray, locations: nil)!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])

    // Three columns of segments; lit count per column = meter level.
    let colors: [NSColor] = [
        NSColor(srgbRed: 0.20, green: 0.90, blue: 0.45, alpha: 1),
        NSColor(srgbRed: 1.00, green: 0.75, blue: 0.15, alpha: 1),
        NSColor(srgbRed: 1.00, green: 0.30, blue: 0.30, alpha: 1)]
    let levels = [3, 5, 4], rows = 6
    let colW = body.width * 0.16, gap = body.width * 0.09
    let segH = body.height * 0.075, segGap = body.height * 0.035
    let totalW = colW * 3 + gap * 2, totalH = segH * CGFloat(rows) + segGap * CGFloat(rows - 1)
    let x0 = body.midX - totalW / 2, y0 = body.midY - totalH / 2
    for c in 0..<3 {
        for r in 0..<rows {
            let rect = CGRect(x: x0 + CGFloat(c) * (colW + gap), y: y0 + CGFloat(r) * (segH + segGap),
                              width: colW, height: segH)
            let seg = CGPath(roundedRect: rect, cornerWidth: segH * 0.3, cornerHeight: segH * 0.3, transform: nil)
            let lit = r < levels[c]
            ctx.saveGState()
            if lit { ctx.setShadow(offset: .zero, blur: s * 0.035, color: colors[c].withAlphaComponent(0.9).cgColor) }
            ctx.addPath(seg)
            ctx.setFillColor(lit ? colors[c].cgColor : NSColor.white.withAlphaComponent(0.07).cgColor)
            ctx.fillPath()
            ctx.restoreGState()
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try render(base).write(to: set.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(base * 2).write(to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try render(1024).write(to: root.appendingPathComponent("Resources/AppIcon.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try p.run(); p.waitUntilExit()
exit(p.terminationStatus)
