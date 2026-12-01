// Generates Resources/AppIcon.icns (an original design: two Mac windows inside sync arrows).
// Run: swift scripts/make-icon.swift   (needs only macOS frameworks)
import AppKit

func drawIcon(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = size / 1024
    ctx.scaleBy(x: s, y: s)

    // macOS icon grid: 824pt tile centred in 1024, with a soft shadow.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(tilePath)
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    // Vertical gradient: #00DCFF at the top → #00B3FF at the bottom.
    let colors = [NSColor(srgbRed: 0x00/255.0, green: 0xDC/255.0, blue: 0xFF/255.0, alpha: 1).cgColor,
                  NSColor(srgbRed: 0x00/255.0, green: 0xB3/255.0, blue: 0xFF/255.0, alpha: 1).cgColor] as CFArray
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    let center = CGPoint(x: 512, y: 512)
    let white = NSColor.white.cgColor
    // Soft shadow so white shapes stand out on the light cyan.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 16,
                  color: NSColor(srgbRed: 0, green: 0.25, blue: 0.45, alpha: 0.30).cgColor)

    // Two circular sync arrows.
    let r: CGFloat = 330
    ctx.setStrokeColor(white)
    ctx.setLineWidth(44)
    ctx.setLineCap(.round)
    for start in [CGFloat(25), CGFloat(205)] {
        let a0 = start * .pi / 180, a1 = (start + 115) * .pi / 180
        ctx.addArc(center: center, radius: r, startAngle: a0, endAngle: a1, clockwise: false)
        ctx.strokePath()
        // Arrowhead: its base sits on the end of the arc, its tip continues along the circle.
        let base = CGPoint(x: center.x + r * cos(a1), y: center.y + r * sin(a1))
        let tipAngle = a1 + 0.28
        let tip = CGPoint(x: center.x + r * cos(tipAngle), y: center.y + r * sin(tipAngle))
        let normal = CGPoint(x: cos(a1), y: sin(a1))
        let half: CGFloat = 64
        ctx.move(to: tip)
        ctx.addLine(to: CGPoint(x: base.x + normal.x * half, y: base.y + normal.y * half))
        ctx.addLine(to: CGPoint(x: base.x - normal.x * half, y: base.y - normal.y * half))
        ctx.closePath()
        ctx.setFillColor(white)
        ctx.fillPath()
    }

    // Two little Mac windows, offset, inside the arrows.
    func window(_ rect: CGRect, alpha: CGFloat) {
        let p = CGPath(roundedRect: rect, cornerWidth: 26, cornerHeight: 26, transform: nil)
        ctx.addPath(p)
        ctx.setFillColor(NSColor.white.withAlphaComponent(alpha).cgColor)
        ctx.fillPath()
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)   // no shadow on the details
        // title bar dots
        let dotY = rect.maxY - 30
        for (i, c) in [NSColor(srgbRed: 1, green: 0.37, blue: 0.34, alpha: 1),
                       NSColor(srgbRed: 1, green: 0.74, blue: 0.18, alpha: 1),
                       NSColor(srgbRed: 0.16, green: 0.79, blue: 0.25, alpha: 1)].enumerated() {
            ctx.setFillColor(c.cgColor)
            ctx.fillEllipse(in: CGRect(x: rect.minX + 26 + CGFloat(i) * 30, y: dotY - 9, width: 18, height: 18))
        }
        // content lines
        ctx.setFillColor(NSColor(srgbRed: 0.0, green: 0.45, blue: 0.75, alpha: 0.40).cgColor)
        for i in 0..<3 {
            let w: CGFloat = [rect.width - 60, rect.width - 100, rect.width - 80][i]
            ctx.fill(CGRect(x: rect.minX + 28, y: rect.maxY - 80 - CGFloat(i) * 32, width: w, height: 14))
        }
        ctx.restoreGState()
    }
    window(CGRect(x: 337, y: 462, width: 220, height: 170), alpha: 0.78)
    window(CGRect(x: 467, y: 392, width: 220, height: 170), alpha: 1.0)
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = CGFloat(base * scale)
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try drawIcon(size: px).representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
try FileManager.default.createDirectory(at: root.appendingPathComponent("docs"), withIntermediateDirectories: true)
try drawIcon(size: 512).representation(using: .png, properties: [:])!
    .write(to: root.appendingPathComponent("docs/icon-preview.png"))
let out = root.appendingPathComponent("Resources/AppIcon.icns")
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try p.run(); p.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
print(p.terminationStatus == 0 ? "Wrote \(out.path)" : "iconutil failed")
