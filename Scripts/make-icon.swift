// Renders the Pulsar app icon into an .iconset folder: swift Scripts/make-icon.swift <out.iconset>
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Pulsar.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Squircle body (Big Sur grid: 824/1024 content box)
    let inset = s * 100 / 1024
    let body = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let path = CGPath(roundedRect: body, cornerWidth: body.width * 0.225, cornerHeight: body.width * 0.225, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: color(0x000000, 0.5))
    ctx.addPath(path); ctx.setFillColor(color(0x05070D)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let bg = CGGradient(colorsSpace: cs, colors: [color(0x0E1730), color(0x05070D)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: s), end: CGPoint(x: 0, y: 0), options: [])
    // grid
    ctx.setStrokeColor(color(0x38E1FF, 0.07)); ctx.setLineWidth(max(1, s / 512))
    var g = body.minX
    while g < body.maxX { ctx.move(to: CGPoint(x: g, y: body.minY)); ctx.addLine(to: CGPoint(x: g, y: body.maxY)); g += body.width / 12 }
    g = body.minY
    while g < body.maxY { ctx.move(to: CGPoint(x: body.minX, y: g)); ctx.addLine(to: CGPoint(x: body.maxX, y: g)); g += body.width / 12 }
    ctx.strokePath()
    // glow
    let glow = CGGradient(colorsSpace: cs, colors: [color(0x38E1FF, 0.35), color(0x8B5CFF, 0.0)] as CFArray, locations: [0, 1])!
    let c = CGPoint(x: s / 2, y: s / 2)
    ctx.drawRadialGradient(glow, startCenter: c, startRadius: 0, endCenter: c, endRadius: body.width * 0.5, options: [])
    ctx.restoreGState()

    // rings
    let r = body.width * 0.30
    ctx.setLineCap(.round)
    ctx.setStrokeColor(color(0xFFFFFF, 0.10)); ctx.setLineWidth(s * 0.035)
    ctx.addArc(center: c, radius: r, startAngle: 0, endAngle: .pi * 2, clockwise: false); ctx.strokePath()
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: s * 0.04, color: color(0x38E1FF, 0.9))
    ctx.setStrokeColor(color(0x38E1FF)); ctx.setLineWidth(s * 0.035)
    ctx.addArc(center: c, radius: r, startAngle: .pi / 2, endAngle: .pi / 2 - .pi * 1.45, clockwise: true); ctx.strokePath()
    ctx.setStrokeColor(color(0x9A6CFF)); ctx.setLineWidth(s * 0.018)
    ctx.addArc(center: c, radius: r * 0.72, startAngle: -.pi / 6, endAngle: -.pi / 6 - .pi * 0.9, clockwise: true); ctx.strokePath()
    // pulse line
    ctx.setStrokeColor(color(0xE8F9FF)); ctx.setLineWidth(s * 0.016); ctx.setLineJoin(.round)
    let w = r * 1.0
    let pts: [(CGFloat, CGFloat)] = [(-1, 0), (-0.45, 0), (-0.25, 0.32), (-0.05, -0.45), (0.15, 0.22), (0.3, 0), (1, 0)]
    ctx.move(to: CGPoint(x: c.x + pts[0].0 * w * 0.62, y: c.y + pts[0].1 * w))
    for p in pts.dropFirst() { ctx.addLine(to: CGPoint(x: c.x + p.0 * w * 0.62, y: c.y + p.1 * w)) }
    ctx.strokePath()
    ctx.restoreGState()

    let img = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: img)
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
