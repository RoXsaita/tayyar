import AppKit
import QuartzCore

/// The SuheilAI look: near-black ink, blood red, warm paper, IBM Plex Sans Arabic, 8 to 12 pt corners.
/// Red always carries white on it or has a white casing, so every mark reads by lightness and shape, never by colour alone.
enum Brand {
    static func rgb(_ h: Int, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
    }
    static let ink = rgb(0x141416), red = rgb(0xB80000), paper = rgb(0xF1ECE3), card = rgb(0xFBF8F2)
    static let line = rgb(0xCFC7B8), soft = rgb(0x46433D), white = rgb(0xFFFFFF), pale = rgb(0xFFFFFF, 0.72)
    static let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    // MARK: type

    /// The brand font lives in the app. Its Latin and Arabic letters are two files, so the Arabic one hangs under the Latin one.
    private static let faces: [Bool: CTFontDescriptor] = {
        var out: [Bool: CTFontDescriptor] = [:]
        func load(_ n: String) -> CTFontDescriptor? {
            guard let u = Bundle.main.url(forResource: n, withExtension: "woff2", subdirectory: "fonts"), let d = try? Data(contentsOf: u) else { return nil }
            return (CTFontManagerCreateFontDescriptorsFromData(d as CFData) as? [CTFontDescriptor])?.first
        }
        for (bold, w) in [(false, "500"), (true, "700")] {
            guard let latin = load("plex-latin-\(w)"), let arabic = load("plex-arabic-\(w)") else { continue }
            out[bold] = CTFontDescriptorCreateCopyWithAttributes(latin, [kCTFontCascadeListAttribute: [arabic]] as CFDictionary)
        }
        return out
    }()
    static func font(_ size: CGFloat, bold: Bool = false) -> NSFont {
        guard let d = faces[bold] else { return .systemFont(ofSize: size, weight: bold ? .bold : .medium) }
        return CTFontCreateWithFontDescriptor(d, size, nil) as NSFont
    }

    /// The first letter with a direction decides, as in any text field.
    static func rtl(_ s: String) -> Bool? {
        for u in s.unicodeScalars where u.properties.isAlphabetic {
            return (0x590...0x8FF).contains(u.value) || (0xFB1D...0xFEFC).contains(u.value)
        }
        return nil
    }

    // MARK: shapes

    /// The paper plane in a square of this size (top-left origin): two wings and the fold between them.
    static func plane(_ s: CGFloat) -> (wings: CGPath, fold: CGPath) {
        func poly(_ p: [(CGFloat, CGFloat)], _ into: CGMutablePath) { into.addLines(between: p.map { CGPoint(x: $0.0 * s, y: $0.1 * s) }); into.closeSubpath() }
        let w = CGMutablePath(), f = CGMutablePath()
        poly([(0.95, 0.06), (0.04, 0.44), (0.35, 0.57)], w)
        poly([(0.95, 0.06), (0.47, 0.64), (0.75, 0.86)], w)
        poly([(0.80, 0.24), (0.36, 0.62), (0.38, 0.92), (0.50, 0.75), (0.43, 0.65)], f)
        return (w, f)
    }
    static func planeLayer(_ s: CGFloat, _ c: CGColor) -> CALayer {
        let l = CALayer(), p = plane(s)
        l.bounds = CGRect(x: 0, y: 0, width: s, height: s)
        for (path, a) in [(p.wings, Float(1)), (p.fold, 0.62)] {
            let x = CAShapeLayer(); x.path = path; x.fillColor = c; x.opacity = a; x.frame = l.bounds; l.addSublayer(x)
        }
        return l
    }

    static var scale: CGFloat = 2
    private static var symbols: [String: CGImage] = [:]
    /// A system symbol as a layer in one colour.
    static func symbol(_ name: String, _ size: CGFloat, _ c: CGColor) -> CALayer {
        let l = CALayer()
        let key = "\(name) \(size) \(c.components ?? [])"
        var img = symbols[key]
        if img == nil, let s = (NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil))?
            .withSymbolConfiguration(.init(pointSize: size, weight: .bold).applying(.init(paletteColors: [NSColor(cgColor: c) ?? .white]))) {
            let px = NSSize(width: s.size.width * scale, height: s.size.height * scale)
            if let ctx = CGContext(data: nil, width: Int(px.width.rounded(.up)), height: Int(px.height.rounded(.up)), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                s.draw(in: NSRect(origin: .zero, size: px))
                NSGraphicsContext.restoreGraphicsState()
                img = ctx.makeImage(); symbols[key] = img
            }
        }
        if let img { l.contents = img; l.contentsScale = scale; l.bounds = CGRect(x: 0, y: 0, width: CGFloat(img.width) / scale, height: CGFloat(img.height) / scale) }
        return l
    }

    /// An app icon as a sharp picture.
    static func picture(_ i: NSImage) -> CGImage? {
        var r = NSRect(x: 0, y: 0, width: 256, height: 256)
        return i.cgImage(forProposedRect: &r, context: nil, hints: nil)
    }

    /// A line that reads on every background: a white casing under a red core, with a thin dark edge outside.
    static func cased(_ path: CGPath, _ width: CGFloat, core: CGColor = Brand.red) -> [CAShapeLayer] {
        [(width + 6.5, rgb(0x141416, 0.35)), (width + 4.5, white), (width, core)].map { w, c in
            let l = CAShapeLayer()
            l.path = path; l.fillColor = nil; l.strokeColor = c; l.lineWidth = w; l.lineCap = .round; l.lineJoin = .round
            return l
        }
    }

    /// The menu bar plane. Sound bars beside it while it listens, speed lines while it works.
    static func menuIcon(listening: Bool, working: Bool) -> NSImage {
        let i = NSImage(size: NSSize(width: 22, height: 18), flipped: true) { _ in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            c.setFillColor(.black)
            func bar(_ x: CGFloat, _ h: CGFloat) { c.addPath(CGPath(roundedRect: CGRect(x: x, y: 9 - h / 2, width: 2.4, height: h), cornerWidth: 1.2, cornerHeight: 1.2, transform: nil)); c.fillPath() }
            if listening { for (k, h) in [6.0, 13, 17, 10, 5].enumerated() { bar(2 + CGFloat(k) * 4, h) }; return true }
            let p = plane(15)
            c.translateBy(x: working ? 6 : 3.5, y: 1.5)
            c.addPath(p.wings); c.fillPath(); c.setAlpha(0.55); c.addPath(p.fold); c.fillPath(); c.setAlpha(1)
            if working { for (x, y, w) in [(-6.0, 11.0, 5.0), (-4.5, 14.2, 6.0)] { c.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: 1.7), cornerWidth: 0.85, cornerHeight: 0.85, transform: nil)); c.fillPath() } }
            return true
        }
        i.isTemplate = true
        return i
    }
}

// MARK: layer helpers

func still(_ f: () -> Void) { CATransaction.begin(); CATransaction.setDisableActions(true); f(); CATransaction.commit() }
func after(_ s: Double, _ f: @escaping @MainActor () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } } }

extension CALayer {
    /// Moves a value with a spring, from where it is on the screen now. It never blocks: the new value counts at once.
    func spring(_ key: String, to v: Any, from: Any? = nil, damping: CGFloat = 24, stiffness: CGFloat = 330, delay: Double = 0) {
        let a = CASpringAnimation(keyPath: key)
        a.fromValue = from ?? presentation()?.value(forKeyPath: key) ?? value(forKeyPath: key)
        a.toValue = v; a.damping = damping; a.stiffness = stiffness; a.mass = 1
        a.duration = min(1.2, a.settlingDuration)
        run(a, key, v, delay)
    }
    func ease(_ key: String, to v: Any, from: Any? = nil, _ dur: Double = 0.2, delay: Double = 0, _ timing: CAMediaTimingFunctionName = .easeOut) {
        let a = CABasicAnimation(keyPath: key)
        a.fromValue = from ?? presentation()?.value(forKeyPath: key) ?? value(forKeyPath: key)
        a.toValue = v; a.duration = dur; a.timingFunction = CAMediaTimingFunction(name: timing)
        run(a, key, v, delay)
    }
    private func run(_ a: CAAnimation, _ key: String, _ v: Any, _ delay: Double) {
        if delay > 0 { a.beginTime = CACurrentMediaTime() + delay; a.fillMode = .backwards }
        still { setValue(v, forKeyPath: key) }
        add(a, forKey: key)
    }
    func loop(_ key: String, _ values: [Any], _ dur: Double, times: [NSNumber]? = nil, linear: Bool = false) {
        let a = CAKeyframeAnimation(keyPath: key)
        a.values = values; a.keyTimes = times; a.duration = dur; a.repeatCount = .infinity
        a.calculationMode = .linear
        if !linear { a.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: max(1, values.count - 1)) }
        add(a, forKey: "loop " + key)
    }
    func fadeAway(_ dur: Double = 0.2, delay: Double = 0) {
        ease("opacity", to: Float(0), dur, delay: delay)
        after(dur + delay + 0.05) { [weak self] in self?.removeFromSuperlayer() }
    }
}

// MARK: words that move

/// Text where each word is its own layer: a new word rises into place, a changed word swaps, old lines slide up.
/// Arabic, English and both in one line are laid out by the system's own bidi rules.
@MainActor final class Words {
    struct Piece { var text: String; var x: CGFloat; var w: CGFloat; var line: Int }
    struct Plan { var pieces: [Piece] = []; var lines = 0; var width: CGFloat = 0; var rtl = false }

    let layer = CALayer()
    private let inner = CALayer()
    private let block = CALayer()            // the red block on the newest word
    private var shown: [(text: String, layer: CALayer, light: Bool)] = []
    private(set) var text = ""
    var highlight = false

    init() {
        layer.masksToBounds = true
        block.backgroundColor = Brand.red; block.cornerRadius = 8; block.opacity = 0
        inner.addSublayer(block)
        layer.addSublayer(inner)
    }

    /// A still picture of the words as they are now, in the same place.
    func copy() -> CALayer? {
        guard !shown.isEmpty, layer.bounds.width > 1, layer.bounds.height > 1 else { return nil }
        let k = Brand.scale, b = layer.bounds
        guard let ctx = CGContext(data: nil, width: Int(b.width * k), height: Int(b.height * k), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: b.height * k); ctx.scaleBy(x: k, y: -k); ctx.translateBy(x: -b.minX, y: -b.minY)
        layer.render(in: ctx)
        guard let img = ctx.makeImage() else { return nil }
        let l = CALayer(); l.anchorPoint = .zero; l.contentsScale = k; l.contents = img; l.frame = layer.frame
        return l
    }

    static func lineHeight(_ f: NSFont) -> CGFloat { (f.pointSize * 1.42).rounded() }

    static func plan(_ text: String, _ font: NSFont, width: CGFloat, rtl: Bool) -> Plan {
        var out = Plan(rtl: rtl)
        for para in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let s = String(para) as NSString
            let ps = NSMutableParagraphStyle(); ps.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
            let a = NSAttributedString(string: s as String, attributes: [.font: font, .paragraphStyle: ps])
            let ts = CTTypesetterCreateWithAttributedString(a)
            var words: [NSRange] = []
            s.enumerateSubstrings(in: NSRange(location: 0, length: s.length), options: .byComposedCharacterSequences) { c, r, _, _ in
                if c?.first?.isWhitespace == true { return }
                if let l = words.last, NSMaxRange(l) == r.location { words[words.count - 1].length += r.length } else { words.append(r) }
            }
            var at = 0
            while at < s.length {
                let n = max(1, CTTypesetterSuggestLineBreak(ts, at, Double(width)))
                let range = NSRange(location: at, length: n)
                let line = CTTypesetterCreateLine(ts, CFRange(location: at, length: n))
                var boxes: [(NSRange, CGFloat, CGFloat)] = words.compactMap { w in
                    let r = NSIntersectionRange(w, range); return r.length > 0 ? (r, .greatestFiniteMagnitude, -.greatestFiniteMagnitude) : nil
                }
                for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                    let k = CTRunGetGlyphCount(run), all = CFRange(location: 0, length: 0)
                    var idx = [CFIndex](repeating: 0, count: k), pos = [CGPoint](repeating: .zero, count: k), adv = [CGSize](repeating: .zero, count: k)
                    CTRunGetStringIndices(run, all, &idx); CTRunGetPositions(run, all, &pos); CTRunGetAdvances(run, all, &adv)
                    for g in 0..<k { if let b = boxes.firstIndex(where: { NSLocationInRange(idx[g], $0.0) }) {
                        boxes[b].1 = min(boxes[b].1, pos[g].x); boxes[b].2 = max(boxes[b].2, pos[g].x + adv[g].width)
                    } }
                }
                boxes.removeAll { $0.2 < $0.1 }
                let lo = boxes.map(\.1).min() ?? 0, hi = boxes.map(\.2).max() ?? 0
                for b in boxes { out.pieces.append(Piece(text: s.substring(with: b.0), x: rtl ? b.1 - hi : b.1 - lo, w: b.2 - b.1, line: out.lines)) }
                out.width = max(out.width, hi - lo)
                out.lines += 1; at += n
            }
        }
        return out
    }

    /// One line as a picture, cut with "…" when it is too long.
    static func line(_ s: String, _ font: NSFont, _ c: CGColor, width: CGFloat) -> CGImage? {
        let rtl = Brand.rtl(s) ?? false
        let ps = NSMutableParagraphStyle(); ps.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
        let at: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: ps, .foregroundColor: NSColor(cgColor: c) ?? .white]
        let all = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: at))
        let l = CTLineCreateTruncatedLine(all, Double(width), .end, CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: at))) ?? all
        let k = Brand.scale, h = lineHeight(font)
        guard let ctx = CGContext(data: nil, width: Int(width * k), height: Int(h * k), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: k, y: k)
        ctx.textPosition = CGPoint(x: 0, y: h * 0.33)
        CTLineDraw(l, ctx)
        return ctx.makeImage()
    }

    private static func image(_ s: String, _ font: NSFont, _ c: CGColor, rtl: Bool, w: CGFloat) -> CGImage? {
        let ps = NSMutableParagraphStyle(); ps.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
        let l = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: font, .paragraphStyle: ps, .foregroundColor: NSColor(cgColor: c) ?? .white]))
        let k = Brand.scale, h = lineHeight(font)
        guard let ctx = CGContext(data: nil, width: Int(((w + 12) * k).rounded(.up)), height: Int((h * k).rounded(.up)), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: k, y: k)
        ctx.textPosition = CGPoint(x: 6, y: h * 0.33)
        CTLineDraw(l, ctx)
        return ctx.makeImage()
    }

    /// Shows the text at this width. `maxLines` keeps the newest lines (live speech) or the first ones (answers).
    /// Returns the size it takes.
    @discardableResult
    func set(_ t: String, _ font: NSFont, _ color: CGColor, width: CGFloat, maxLines: Int, rtl: Bool, newest: Bool = false, fresh: Bool = false, plan known: Plan? = nil) -> CGSize {
        let p = known ?? Words.plan(t, font, width: width, rtl: rtl)
        let h = Words.lineHeight(font)
        let from = newest ? max(0, p.lines - maxLines) : 0
        let vis = min(maxLines, p.lines)
        text = t
        if fresh { still { for s in shown { s.layer.removeFromSuperlayer() }; block.opacity = 0 }; shown = [] }
        still { layer.contentsScale = Brand.scale }
        let edge = width
        var fresher = 0
        for (i, piece) in p.pieces.enumerated() {
            let last = highlight && i == p.pieces.count - 1
            let x = (rtl ? edge + piece.x : piece.x) + piece.w / 2
            let at = CGPoint(x: x, y: CGFloat(piece.line) * h + h / 2)
            let far = piece.line < from - 1 || piece.line >= from + maxLines
            if i < shown.count {
                let old = shown[i]
                if old.text != piece.text || old.light != last || (old.layer.contents == nil && !far) {
                    still {
                        old.layer.contents = Words.image(piece.text, font, last ? Brand.white : color, rtl: rtl, w: piece.w)
                        old.layer.bounds.size = CGSize(width: piece.w + 12, height: h)
                    }
                    if old.text != piece.text { old.layer.ease("opacity", to: Float(1), from: Float(0.2), 0.16) }
                    shown[i].text = piece.text; shown[i].light = last
                }
                if old.layer.position != at { old.layer.spring("position", to: NSValue(point: at)) }
            } else {
                let l = CALayer()
                l.contentsScale = Brand.scale
                l.bounds = CGRect(x: 0, y: 0, width: piece.w + 12, height: h); l.position = at
                if !far { l.contents = Words.image(piece.text, font, last ? Brand.white : color, rtl: rtl, w: piece.w) }
                still { inner.addSublayer(l) }
                if !far && !Brand.calm {
                    let d = min(0.22, Double(fresher) * 0.022); fresher += 1
                    l.spring("position", to: NSValue(point: at), from: NSValue(point: CGPoint(x: at.x, y: at.y + h * 0.55)), damping: 20, delay: d)
                    l.ease("opacity", to: Float(1), from: Float(0), 0.16, delay: d)
                }
                shown.append((piece.text, l, last))
            }
        }
        while shown.count > p.pieces.count { shown.removeLast().layer.fadeAway(0.1) }
        if highlight, let b = p.pieces.last {
            let r = CGRect(x: (rtl ? edge + b.x : b.x) - 5, y: CGFloat(b.line) * h + 2, width: b.w + 10, height: h - 4)
            // It slides along a line, and jumps to a new line.
            if block.opacity < 0.5 || abs(block.position.y - r.midY) > 2 {
                still { block.position = CGPoint(x: r.midX, y: r.midY); block.bounds.size = r.size }
                block.removeAllAnimations()
                if !Brand.calm { block.spring("transform.scale", to: 1.0, from: 0.75, damping: 20, stiffness: 700) }
            }
            block.ease("position", to: NSValue(point: CGPoint(x: r.midX, y: r.midY)), 0.09)
            block.ease("bounds.size", to: NSValue(size: r.size), 0.09)
            block.ease("opacity", to: Float(1), 0.1)
        } else if block.opacity > 0 { block.ease("opacity", to: Float(0), 0.15) }
        let up = CGPoint(x: 0, y: -CGFloat(from) * h)
        if fresh { still { inner.position = up } } else if inner.position != up { inner.spring("position", to: NSValue(point: up)) }
        return CGSize(width: p.width, height: CGFloat(vis) * h)
    }

    /// The last word loses its red block: the words are final.
    func settle(_ font: NSFont, _ color: CGColor, width: CGFloat, maxLines: Int, rtl: Bool) {
        guard highlight else { return }
        highlight = false
        set(text, font, color, width: width, maxLines: maxLines, rtl: rtl, newest: true)
    }
}
