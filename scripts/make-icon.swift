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
    let space = CGColorSpaceCreateDeviceRGB()
    func white(_ a: CGFloat) -> CGColor { NSColor(white: 1, alpha: a).cgColor }
    let tint = NSColor(srgbRed: 0.0, green: 0.55, blue: 0.85, alpha: 1)

    // "Liquid glass" fill for a shape: soft drop shadow, translucent white body with a
    // vertical gradient, a faint cyan refraction tint at the bottom, a specular highlight
    // across the top, and a thin bright rim.
    func glass(_ path: CGPath, opacity: CGFloat = 1) {
        let box = path.boundingBoxOfPath
        // drop shadow
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 22,
                      color: NSColor(srgbRed: 0, green: 0.22, blue: 0.42, alpha: 0.32 * opacity).cgColor)
        ctx.addPath(path)
        ctx.setFillColor(white(0.35 * opacity))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        // body: brighter at the top, more see-through at the bottom
        let body = CGGradient(colorsSpace: space, colors: [white(0.92 * opacity), white(0.62 * opacity)] as CFArray,
                              locations: [0, 1])!
        ctx.drawLinearGradient(body, start: CGPoint(x: box.midX, y: box.maxY), end: CGPoint(x: box.midX, y: box.minY), options: [])
        // refraction tint picking up the background near the bottom edge
        let refr = CGGradient(colorsSpace: space,
                              colors: [tint.withAlphaComponent(0).cgColor, tint.withAlphaComponent(0.22 * opacity).cgColor] as CFArray,
                              locations: [0, 1])!
        ctx.drawLinearGradient(refr, start: CGPoint(x: box.midX, y: box.midY), end: CGPoint(x: box.midX, y: box.minY), options: [])
        // specular highlight: a bright band across the top
        let spec = CGGradient(colorsSpace: space, colors: [white(0.75 * opacity), white(0)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(spec, start: CGPoint(x: box.midX, y: box.maxY), end: CGPoint(x: box.midX, y: box.maxY - min(60, box.height * 0.45)), options: [])
        // inner rim: stroke clipped to the inside, so it reads as a lit edge
        ctx.addPath(path)
        ctx.setStrokeColor(white(0.95 * opacity))
        ctx.setLineWidth(5)
        ctx.strokePath()
        ctx.restoreGState()

        // faint outer edge so the shape separates from the light background
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor(srgbRed: 0, green: 0.3, blue: 0.5, alpha: 0.10 * opacity).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokePath()
    }

    // Each arrow is ONE shape: the stroked arc unioned with its head, so there's no seam.
    let r: CGFloat = 330
    func arrow(startDegrees: CGFloat) -> CGPath {
        let a0 = startDegrees * .pi / 180, a1 = (startDegrees + 115) * .pi / 180
        let arc = CGMutablePath()
        arc.addArc(center: center, radius: r, startAngle: a0, endAngle: a1 + 0.02, clockwise: false)
        let shaft = arc.copy(strokingWithWidth: 44, lineCap: .round, lineJoin: .round, miterLimit: 10)
        let base = CGPoint(x: center.x + r * cos(a1), y: center.y + r * sin(a1))
        let tipAngle = a1 + 0.28
        let tip = CGPoint(x: center.x + r * cos(tipAngle), y: center.y + r * sin(tipAngle))
        let n = CGPoint(x: cos(a1), y: sin(a1))
        let half: CGFloat = 64
        let head = CGMutablePath()
        head.move(to: tip)
        head.addLine(to: CGPoint(x: base.x + n.x * half, y: base.y + n.y * half))
        head.addLine(to: CGPoint(x: base.x - n.x * half, y: base.y - n.y * half))
        head.closeSubpath()
        // Round the head's corners slightly, then merge with the shaft.
        let roundedHead = head.copy(strokingWithWidth: 10, lineCap: .round, lineJoin: .round, miterLimit: 10).union(head)
        return shaft.union(roundedHead)
    }
    glass(arrow(startDegrees: 25))
    glass(arrow(startDegrees: 205))

    // Two frosted Mac windows, offset, inside the arrows.
    func window(_ rect: CGRect, opacity: CGFloat) {
        let p = CGPath(roundedRect: rect, cornerWidth: 28, cornerHeight: 28, transform: nil)
        glass(p, opacity: opacity)
        // title bar dots
        let dotY = rect.maxY - 30
        for (i, c) in [NSColor(srgbRed: 1, green: 0.37, blue: 0.34, alpha: 1),
                       NSColor(srgbRed: 1, green: 0.74, blue: 0.18, alpha: 1),
                       NSColor(srgbRed: 0.16, green: 0.79, blue: 0.25, alpha: 1)].enumerated() {
            ctx.setFillColor(c.withAlphaComponent(0.55 + 0.45 * opacity).cgColor)
            ctx.fillEllipse(in: CGRect(x: rect.minX + 26 + CGFloat(i) * 30, y: dotY - 9, width: 18, height: 18))
        }
        // content lines
        ctx.setFillColor(NSColor(srgbRed: 0.0, green: 0.42, blue: 0.72, alpha: 0.30 + 0.15 * opacity).cgColor)
        for i in 0..<3 {
            let w: CGFloat = [rect.width - 60, rect.width - 100, rect.width - 80][i]
            let line = CGPath(roundedRect: CGRect(x: rect.minX + 28, y: rect.maxY - 80 - CGFloat(i) * 32, width: w, height: 14),
                              cornerWidth: 7, cornerHeight: 7, transform: nil)
            ctx.addPath(line)
            ctx.fillPath()
        }
    }
    window(CGRect(x: 337, y: 462, width: 220, height: 170), opacity: 0.75)
    window(CGRect(x: 467, y: 392, width: 220, height: 170), opacity: 1.0)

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
