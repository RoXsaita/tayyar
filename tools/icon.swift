// Draws the app icon: a white paper plane on a dark tile. Run: swift tools/icon.swift OUT.iconset
import AppKit
let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (pt, sc) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let px = pt * sc, s = CGFloat(px) / 1024
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: s, y: s)
    c.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)); c.clip()
    c.drawLinearGradient(CGGradient(colorsSpace: nil, colors: [CGColor(gray: 0.24, alpha: 1), CGColor(gray: 0.05, alpha: 1)] as CFArray, locations: [0, 1])!, start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
    func poly(_ p: [(CGFloat, CGFloat)], _ g: CGFloat) { c.beginPath(); c.addLines(between: p.map { CGPoint(x: $0.0, y: $0.1) }); c.closePath(); c.setFillColor(CGColor(gray: g, alpha: 1)); c.fillPath() }
    poly([(790, 762), (232, 540), (424, 462)], 1)          // left wing
    poly([(790, 762), (424, 462), (430, 262), (510, 398)], 0.55)   // fold
    poly([(790, 762), (478, 432), (660, 300)], 0.93)       // right wing
    let rep = NSBitmapImageRep(cgImage: c.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(pt)x\(pt)\(sc == 2 ? "@2x" : "").png"))
}
