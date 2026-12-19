// Dessine l'icône : swift icon/make-icon.swift  →  icon/Lucarne.icns
import AppKit

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let g = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = g
    let c = g.cgContext
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    func rgb(_ h: Int, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a) }
    func gradient(_ a: CGColor, _ b: CGColor) -> CGGradient { CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [a, b] as CFArray, locations: [0, 1])! }
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
    func rounded(_ p: [CGPoint], _ r: CGFloat) -> CGPath {
        let m = CGMutablePath(), n = p.count
        m.move(to: pt((p[n - 1].x + p[0].x) / 2, (p[n - 1].y + p[0].y) / 2))
        for i in 0..<n { m.addArc(tangent1End: p[i], tangent2End: p[(i + 1) % n], radius: r) }
        m.closeSubpath(); return m
    }
    func fill(_ path: CGPath, _ a: CGColor, _ b: CGColor, from: CGPoint, to: CGPoint) {
        c.saveGState(); c.addPath(path); c.clip()
        c.drawLinearGradient(gradient(a, b), start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }

    // Fond : encre, au gabarit macOS (824 px sur 1024).
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10 * CGFloat(px) / 1024), blur: 24 * CGFloat(px) / 1024, color: rgb(0, 0.35))
    c.addPath(tile); c.setFillColor(rgb(0x10141B)); c.fillPath()
    c.restoreGState()
    c.saveGState()
    fill(tile, rgb(0x232B3A), rgb(0x07090E), from: pt(300, 924), to: pt(724, 100))
    c.addPath(tile); c.clip()

    // Une vitre et la lumière qu'elle projette au sol : ensemble, le L de Lucarne. Tout est à 45°.
    c.translateBy(x: 512, y: 512); c.scaleBy(x: 0.92, y: 0.92); c.translateBy(x: -517, y: -521)
    let x: CGFloat = 258, y: CGFloat = 262, top: CGFloat = 780, w: CGFloat = 208, gap: CGFloat = 34, reach: CGFloat = 300, f = x + gap * 0.4
    c.drawRadialGradient(gradient(rgb(0x1E7BFF, 0.42), rgb(0x1E7BFF, 0)), startCenter: pt(560, 330), startRadius: 0, endCenter: pt(560, 330), endRadius: 430, options: [])
    fill(rounded([pt(f, y), pt(f + w, y + w), pt(f + w + reach, y + w), pt(f + reach, y)], 30), rgb(0x5AD4FF), rgb(0x1B5BFF), from: pt(x + w, y + w), to: pt(x + w + reach - 60, y))
    fill(rounded([pt(x, top), pt(x + w, top), pt(x + w, y + w + gap), pt(x, y + gap)], 30), rgb(0xFFFFFF), rgb(0xC4EDFF), from: pt(x, top), to: pt(x + w, y + w / 2))
    c.restoreGState()

    // Liseré de lumière sur l'arête.
    c.saveGState(); c.addPath(tile); c.clip()
    c.setStrokeColor(rgb(0xFFFFFF, 0.14)); c.setLineWidth(7); c.addPath(tile); c.strokePath()
    c.restoreGState()
    g.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let set = FileManager.default.temporaryDirectory.appendingPathComponent("Lucarne-\(UUID()).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
// Pas de 16 ni 32 px : macOS les poserait sur une plaque grise. Il réduit très bien les grandes tailles.
for s in [128, 256, 512] {
    try draw(s).write(to: set.appendingPathComponent("icon_\(s)x\(s).png"))
    try draw(s * 2).write(to: set.appendingPathComponent("icon_\(s)x\(s)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", here.appendingPathComponent("Lucarne.icns").path]
try p.run(); p.waitUntilExit()
try FileManager.default.removeItem(at: set)
exit(p.terminationStatus)
