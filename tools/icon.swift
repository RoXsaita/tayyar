// Draws the app icon: a white paper plane on a red tile (SuheilAI brand).
// Run: swift tools/icon.swift OUT.iconset && iconutil -c icns OUT.iconset -o Resources/AppIcon.icns
import AppKit
let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ h: Int, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a) }
for (pt, sc) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let px = pt * sc, s = CGFloat(px) / 1024
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: s, y: s)
    c.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)); c.clip()
    c.setFillColor(rgb(0xB80000)); c.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
    // The plane of the app (Brand.plane), 590 wide, with its flight path behind it.
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: 222 + x * 590, y: 802 - y * 590) }
    func poly(_ q: [(CGFloat, CGFloat)], _ col: CGColor) { c.beginPath(); c.addLines(between: q.map { p($0.0, $0.1) }); c.closePath(); c.setFillColor(col); c.fillPath() }
    if px >= 64 {
        c.setStrokeColor(rgb(0xFFFFFF, 0.55)); c.setLineWidth(20); c.setLineCap(.round); c.setLineDash(phase: 0, lengths: [0.01, 52])
        c.move(to: CGPoint(x: 150, y: 140)); c.addQuadCurve(to: p(0.33, 0.80), control: CGPoint(x: 330, y: 170)); c.strokePath()
        c.setLineDash(phase: 0, lengths: [])
    }
    poly([(0.80, 0.24), (0.36, 0.62), (0.38, 0.92), (0.50, 0.75), (0.43, 0.65)], rgb(0xE3A9A9))
    poly([(0.95, 0.06), (0.04, 0.44), (0.35, 0.57)], rgb(0xFFFFFF))
    poly([(0.95, 0.06), (0.47, 0.64), (0.75, 0.86)], rgb(0xFFFFFF))
    let rep = NSBitmapImageRep(cgImage: c.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(pt)x\(pt)\(sc == 2 ? "@2x" : "").png"))
}
