import AppKit
import QuartzCore

/// The flight layer: Tayyar's paper plane, and one motion for each kind of action, so you see what it does.
///   click      the plane flies to the target on a dotted path, four corners close around the target, a press rings out
///   type       a dark ribbon beside the field writes the text
///   keys       key caps go down one after the other above the card
///   scroll     arrows stream along the edge of the area
///   open app   the app's icon jumps out of the card, then opens into its window
///   open page  the address writes itself, and a line runs along the top of the window until the page is there
///   window     a white outline slides from the old place to the new one
///   look/read  a band of light goes once over the window
/// No animation ever delays an action: they start with it and end by themselves.
@MainActor final class Magic {
    let stage: Stage
    weak var hud: HUD?
    private var root: CALayer { stage.flight }
    private var size: CGSize { stage.size }
    private let plane = CALayer(), body = CALayer()
    private(set) var flying = false
    private var edges: [CALayer] = []
    private var chips: [CALayer] = []            // the ribbon or the key caps on show
    private var lockLayers: [CALayer] = []
    private var iconLayer: CALayer?, iconAt = Date.distantPast
    private var pageLine: CALayer?
    /// The frame of the thing that the next click aims at.
    var target: CGRect?
    /// Strokes the user drew, in global top-left points. Claude sees them in its screenshots.
    var strokes: [[CGPoint]] { stage.view?.strokes ?? [] }

    init(stage: Stage, hud: HUD?) {
        self.stage = stage; self.hud = hud
        buildEdges(); buildPlane()
        stage.onFit.append { [weak self] in self?.buildEdges() }
    }

    // MARK: the plane

    /// The nose is the tip, at (0,0), and points up and left like a normal pointer.
    private func buildPlane() {
        func poly(_ p: [(CGFloat, CGFloat)]) -> CGPath { let q = CGMutablePath(); q.addLines(between: p.map { CGPoint(x: $0.0, y: $0.1) }); q.closeSubpath(); return q }
        let whole = poly([(0, 0), (8, 34), (15.5, 21.5), (24, 30), (30, 24), (21.5, 15.5), (34, 8)])
        let parts: [(CGPath, CGColor)] = [(whole, Brand.white), (poly([(0, 0), (8, 34), (17, 17)]), Brand.white), (poly([(0, 0), (17, 17), (34, 8)]), Brand.red), (poly([(12.6, 24.2), (24, 30), (0, 0)]), Brand.rgb(0xD9D3C8)), (poly([(0, 0), (30, 24), (24.2, 12.6)]), Brand.rgb(0x7D0000))]
        for (i, (p, c)) in parts.enumerated() {
            let l = CAShapeLayer(); l.path = p; l.fillColor = c; l.lineJoin = .round
            if i == 0 { l.strokeColor = Brand.white; l.lineWidth = 6; l.shadowColor = Brand.ink; l.shadowOpacity = 0.6; l.shadowRadius = 5; l.shadowOffset = CGSize(width: 0, height: 3) }
            else { l.strokeColor = Brand.ink; l.lineWidth = 1 }
            body.addSublayer(l)
        }
        for l in [plane, body] { l.anchorPoint = .zero; l.bounds = .zero }
        body.sublayerTransform = CATransform3DMakeScale(1.2, 1.2, 1)
        plane.opacity = 0; plane.zPosition = 10
        plane.addSublayer(body)
        still { root.addSublayer(plane) }
    }

    /// Fly to a point on a soft curve. Returns the travel time, so a press can land when the plane arrives.
    private var landsAt: CFTimeInterval = 0, trips = 0
    @discardableResult
    func glide(to p: CGPoint) -> CFTimeInterval {
        trips += 1
        var from = plane.presentation()?.position ?? plane.position
        if !flying {
            flying = true
            from = hud?.visible == true ? hud!.hangar : CGPoint(x: p.x + 60, y: p.y + 90)
            plane.ease("opacity", to: Float(1), from: Float(0), 0.06)
            plane.spring("transform.scale", to: 1.0, from: 0.3, damping: 20, stiffness: 400)
        }
        let dx = p.x - from.x, dy = p.y - from.y, dist = hypot(dx, dy)
        guard dist > 3 else { still { plane.position = p }; return 0 }
        let travel = min(0.34, max(0.13, Double(dist) / 2600))
        landsAt = CACurrentMediaTime() + travel
        // The curve bends to one side, a little more on long flights.
        let bend = min(110, dist * 0.2) * (dx >= 0 ? -1 : 1)
        let mid = CGPoint(x: from.x + dx * 0.5 - dy / dist * bend, y: from.y + dy * 0.5 + dx / dist * bend)
        let path = CGMutablePath(); path.move(to: from); path.addQuadCurve(to: p, control: mid)
        let a = CAKeyframeAnimation(keyPath: "position"); a.path = path; a.calculationMode = .paced; a.duration = travel
        a.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.1, 0.2, 1)
        plane.add(a, forKey: "position")
        still { plane.position = p }
        if !Brand.calm {
            // The nose follows the flight, then turns back to rest.
            func turn(_ x: CGFloat, _ y: CGFloat) -> Double { var t = atan2(Double(y), Double(x)) + 2.356; while t > .pi { t -= 2 * .pi }; while t < -.pi { t += 2 * .pi }; return t }
            let r = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            r.values = [turn(mid.x - from.x, mid.y - from.y), turn(p.x - mid.x, p.y - mid.y), 0]
            r.keyTimes = [0, 0.6, 1]; r.duration = travel + 0.16
            r.timingFunction = CAMediaTimingFunction(name: .easeOut)
            body.add(r, forKey: "turn")
            if dist > 70 { contrail(path, travel) }
        }
        return travel
    }

    /// The dotted path behind the plane.
    private func contrail(_ path: CGPath, _ travel: Double) {
        for l in [(8.5, Brand.rgb(0x141416, 0.45)), (7.0, Brand.white), (4.6, Brand.red)].map({ w, c in let l = CAShapeLayer(); l.path = path; l.fillColor = nil; l.strokeColor = c; l.lineWidth = w; l.lineCap = .round; return l }) {
            l.lineDashPattern = [0.01, 17]
            still { root.insertSublayer(l, below: plane) }
            l.ease("strokeEnd", to: 1.0, from: 0.0, travel, .easeOut)
            l.ease("strokeStart", to: 1.0, from: 0.0, 0.34, delay: travel * 0.7, .easeIn)
            after(travel + 0.42) { l.removeFromSuperlayer() }
        }
    }

    // MARK: click

    /// Four corners close around the target.
    private func lock(_ r: CGRect, hold: Double) {
        lockLayers.forEach { $0.fadeAway(0.08) }
        let box = r.insetBy(dx: -5, dy: -5), len = min(16, box.width / 3, box.height / 2.4), c: CGFloat = 7
        let p = CGMutablePath()
        for (x, y, sx, sy) in [(box.minX, box.minY, 1.0, 1.0), (box.maxX, box.minY, -1, 1), (box.maxX, box.maxY, -1, -1), (box.minX, box.maxY, 1, -1)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
            p.move(to: CGPoint(x: x + sx * (c + len), y: y))
            p.addLine(to: CGPoint(x: x + sx * c, y: y))
            p.addQuadCurve(to: CGPoint(x: x, y: y + sy * c), control: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x, y: y + sy * (c + len)))
        }
        let g = CALayer(); g.frame = CGRect(origin: .zero, size: size)
        g.anchorPoint = CGPoint(x: box.midX / size.width, y: box.midY / size.height); g.position = CGPoint(x: box.midX, y: box.midY)
        Brand.cased(p, 3).forEach { g.addSublayer($0) }
        still { root.insertSublayer(g, below: plane) }
        let big = 1 + min(0.9, 70 / max(60, max(box.width, box.height)))
        g.spring("transform.scale", to: 1.0, from: big, damping: 21, stiffness: 420)
        g.ease("opacity", to: Float(1), from: Float(0), 0.1)
        lockLayers = [g]
        g.fadeAway(0.18, delay: hold)
    }

    /// The press where the click lands, timed to the plane's arrival.
    func ripple(at p: CGPoint, count: Int = 1, delay: CFTimeInterval = 0) {
        let aim = target.flatMap { $0.insetBy(dx: -4, dy: -4).contains(p) && $0.width < size.width * 0.8 && $0.height < size.height * 0.6 ? $0 : nil } ?? CGRect(x: p.x - 20, y: p.y - 20, width: 40, height: 40)
        target = nil
        lock(aim, hold: delay + 0.42)
        // The target itself flashes when it is pressed.
        let flash = CALayer(); flash.frame = aim; flash.cornerRadius = min(8, aim.height / 3); flash.backgroundColor = Brand.rgb(0xB80000, 0.32); flash.borderColor = Brand.white; flash.borderWidth = 1.5; flash.opacity = 0
        still { root.insertSublayer(flash, below: plane) }
        let f = CAKeyframeAnimation(keyPath: "opacity"); f.values = [0, 1, 0]; f.keyTimes = [0, 0.2, 1]; f.duration = 0.34
        f.beginTime = CACurrentMediaTime() + delay; f.fillMode = .backwards; flash.add(f, forKey: "flash")
        after(delay + 0.5) { flash.removeFromSuperlayer() }
        for i in 0..<max(1, count) {
            let t = delay + Double(i) * 0.12
            let ring = CGPath(ellipseIn: CGRect(x: -26, y: -26, width: 52, height: 52), transform: nil)
            let rays = CGMutablePath()
            for k in 0..<8 { let a = Double(k) * .pi / 4 + .pi / 8; rays.move(to: CGPoint(x: cos(a) * 30, y: sin(a) * 30)); rays.addLine(to: CGPoint(x: cos(a) * 40, y: sin(a) * 40)) }
            for (path, w, lo, hi) in [(ring, 3.5, 0.2, 1.25), (rays as CGPath, 3.0, 0.4, 1.15)] {
                if path === rays && Brand.calm { continue }
                let g = CALayer(); g.position = p; g.opacity = 0
                Brand.cased(path, w).forEach { g.addSublayer($0) }
                still { root.insertSublayer(g, below: plane) }
                let s = CABasicAnimation(keyPath: "transform.scale"); s.fromValue = lo; s.toValue = hi
                let o = CAKeyframeAnimation(keyPath: "opacity"); o.values = [0, 1, 0]; o.keyTimes = [0, 0.12, 1]
                let a = CAAnimationGroup(); a.animations = [s, o]; a.duration = 0.46; a.timingFunction = CAMediaTimingFunction(name: .easeOut)
                a.beginTime = CACurrentMediaTime() + t; a.fillMode = .backwards
                g.add(a, forKey: "ring")
                after(t + 0.6) { g.removeFromSuperlayer() }
            }
            let d = CAKeyframeAnimation(keyPath: "transform.scale"); d.values = [1, 0.72, 1.08, 1]; d.duration = 0.24
            d.beginTime = CACurrentMediaTime() + t; d.fillMode = .backwards
            body.add(d, forKey: "press\(i)")
        }
    }

    // MARK: ribbons and keys

    /// Where a ribbon stands: beside the plane, or above the card when the plane is away.
    private func seat(_ s: CGSize) -> CGPoint {
        guard flying else { let t = hud?.visible == true ? hud!.top : CGPoint(x: size.width / 2, y: size.height * 0.8); return CGPoint(x: t.x, y: t.y - 58 - s.height / 2) }
        let p = plane.position
        return CGPoint(x: min(size.width - s.width / 2 - 12, max(s.width / 2 + 12, p.x + 34 + s.width / 2)), y: min(size.height - s.height / 2 - 12, p.y + 44 + s.height / 2))
    }
    private func clearChips() { chips.forEach { $0.fadeAway(0.1) }; chips = [] }

    /// The text that goes into the field writes itself on a dark ribbon, with a red cursor at its end.
    func type(_ text: String) { ribbon(text, glyph: nil) }

    private func ribbon(_ raw: String, glyph: String?, hold: Double = 0.9, at place: CGPoint? = nil) {
        clearChips()
        let flat = raw.replacingOccurrences(of: "\n", with: " ↩ ")
        let t = flat.count > 46 ? "…" + flat.suffix(45) : flat
        let rtl = Brand.rtl(t) ?? false, font = Brand.font(17, bold: true), lead: CGFloat = glyph == nil ? 14 : 42
        let ps = NSMutableParagraphStyle(); ps.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
        let a = NSAttributedString(string: t, attributes: [.font: font, .paragraphStyle: ps, .foregroundColor: NSColor.white])
        let w = (CTLineGetTypographicBounds(CTLineCreateWithAttributedString(a), nil, nil, nil) + 2).rounded(.up), s = CGSize(width: w + lead + 24, height: 40)
        let b = CALayer(); b.bounds = CGRect(origin: .zero, size: s); b.position = place ?? seat(s)
        b.backgroundColor = Brand.ink; b.cornerRadius = 10; b.borderWidth = 1; b.borderColor = Brand.rgb(0xFFFFFF, 0.35)
        b.shadowColor = Brand.rgb(0); b.shadowOpacity = 0.35; b.shadowRadius = 10; b.shadowOffset = CGSize(width: 0, height: 4)
        if let glyph { let g = Brand.symbol(glyph, 16, Brand.white); g.position = CGPoint(x: 22, y: 20); b.addSublayer(g) }
        let win = CALayer(); win.masksToBounds = true; win.anchorPoint = CGPoint(x: rtl ? 1 : 0, y: 0)
        win.position = CGPoint(x: rtl ? lead + w : lead, y: 0); win.bounds = CGRect(x: 0, y: 0, width: w, height: 40)
        let tx = CATextLayer(); tx.contentsScale = Brand.scale; tx.string = a; tx.isWrapped = false; tx.frame = CGRect(x: 0, y: 7, width: w, height: 28)
        win.addSublayer(tx); b.addSublayer(win)
        let cur = CALayer(); cur.backgroundColor = Brand.red; cur.borderColor = Brand.white; cur.borderWidth = 1; cur.cornerRadius = 2; cur.bounds = CGRect(x: 0, y: 0, width: 9, height: 24)
        let end = rtl ? lead - 6 : lead + w + 7
        cur.position = CGPoint(x: end, y: 20); b.addSublayer(cur)
        still { root.insertSublayer(b, below: plane) }
        chips = [b]
        let dur = Brand.calm ? 0 : min(0.55, max(0.12, Double(t.count) * 0.02))
        if dur > 0 {
            win.ease("bounds", to: NSValue(rect: CGRect(x: 0, y: 0, width: w, height: 40)), from: NSValue(rect: CGRect(x: rtl ? w : 0, y: 0, width: 0, height: 40)), dur, .linear)
            cur.ease("position.x", to: end, from: rtl ? lead + w : lead, dur, .linear)
        }
        b.spring("transform.scale", to: 1.0, from: 0.8, damping: 20, stiffness: 420)
        b.ease("opacity", to: Float(1), from: Float(0), 0.08)
        b.fadeAway(0.2, delay: dur + hold)
    }

    /// Key caps go down one after the other.
    func keys(_ names: [String], times: Int = 1) {
        clearChips()
        let some = Array(names.prefix(9)) + (names.count > 9 ? ["…"] : []) + (times > 1 ? ["×\(times)"] : [])
        let font = Brand.font(20, bold: true)
        let ws = some.map { max(46, ($0 as NSString).size(withAttributes: [.font: font]).width + 26) }
        let total = ws.reduce(0, +) + CGFloat(some.count - 1) * 8
        let c = seat(CGSize(width: total, height: 52))
        var x = c.x - total / 2
        for (i, n) in some.enumerated() {
            let count = n.hasPrefix("×") || n == "…"
            let k = CALayer(); k.bounds = CGRect(x: 0, y: 0, width: ws[i], height: 52); k.position = CGPoint(x: x + ws[i] / 2, y: c.y); x += ws[i] + 8
            let foot = CALayer(); foot.frame = CGRect(x: 0, y: 5, width: ws[i], height: 47); foot.cornerRadius = 10; foot.backgroundColor = Brand.ink
            foot.shadowColor = Brand.rgb(0); foot.shadowOpacity = 0.35; foot.shadowRadius = 9; foot.shadowOffset = CGSize(width: 0, height: 4)
            let cap = CALayer(); cap.frame = CGRect(x: 0, y: 0, width: ws[i], height: 46); cap.cornerRadius = 10
            cap.backgroundColor = count ? Brand.red : Brand.card; cap.borderWidth = 1.5; cap.borderColor = count ? Brand.white : Brand.ink
            let t = CATextLayer(); t.contentsScale = Brand.scale; t.alignmentMode = .center
            t.string = NSAttributedString(string: n, attributes: [.font: font, .foregroundColor: NSColor(cgColor: count ? Brand.white : Brand.ink)!]); t.frame = CGRect(x: 0, y: 8, width: ws[i], height: 32)
            cap.addSublayer(t); k.addSublayer(foot); k.addSublayer(cap)
            still { root.insertSublayer(k, below: plane) }
            chips.append(k)
            let d = Double(i) * 0.05
            k.spring("transform.scale", to: 1.0, from: 0.6, damping: 20, stiffness: 460, delay: d * 0.6)
            k.ease("opacity", to: Float(1), from: Float(0), 0.07, delay: d * 0.6)
            if !count {
                let a = CAKeyframeAnimation(keyPath: "transform.translation.y"); a.values = [0, 5, 5, 0]; a.keyTimes = [0, 0.3, 0.6, 1]; a.duration = 0.2
                a.beginTime = CACurrentMediaTime() + 0.1 + d; cap.add(a, forKey: "down")
            }
            k.fadeAway(0.2, delay: 0.85 + Double(some.count) * 0.05)
        }
    }

    // MARK: held keys

    private var heldCaps: [String: CALayer] = [:], heldOrder: [String] = []
    /// Keys that stay down: dark, pressed-in caps with white signs and a white line under them, for as long as they are down.
    /// With a time, the line gets shorter until the key comes up. A cap that comes up turns light and goes away.
    func held(_ now: [(String, Date?)]) {
        for n in heldOrder where !now.contains(where: { $0.0 == n }) {
            guard let k = heldCaps.removeValue(forKey: n) else { continue }
            if let cap = k.sublayers?.last { still { cap.backgroundColor = Brand.card; cap.position.y -= 5; cap.sublayers?.last?.isHidden = true
                if let t = cap.sublayers?.first as? CATextLayer { t.string = NSAttributedString(string: n, attributes: [.font: Brand.font(24, bold: true), .foregroundColor: NSColor(cgColor: Brand.ink)!]) } } }
            k.fadeAway(0.18, delay: 0.05)
        }
        heldOrder = now.map(\.0)
        guard !now.isEmpty else { return }
        clearChips()
        let ws = heldOrder.map { max(58, ($0 as NSString).size(withAttributes: [.font: Brand.font(24, bold: true)]).width + 30) }
        let total = ws.reduce(0, +) + CGFloat(ws.count - 1) * 10
        // Low in the left corner: the middle of the screen belongs to the game.
        let y = stage.usable.maxY - 62
        var x = stage.usable.minX + 34
        _ = total
        for (i, (n, until)) in now.enumerated() {
            let w = ws[i], at = CGPoint(x: x + w / 2, y: y); x += w + 10
            let k: CALayer, isNew = heldCaps[n] == nil
            if let old = heldCaps[n] { k = old; if k.position != at { k.spring("position", to: NSValue(point: at), damping: 26) } }
            else {
                k = CALayer(); k.bounds = CGRect(x: 0, y: 0, width: w, height: 64); k.position = at
                let foot = CALayer(); foot.frame = CGRect(x: 0, y: 6, width: w, height: 58); foot.cornerRadius = 12; foot.backgroundColor = Brand.ink; foot.borderWidth = 1.5; foot.borderColor = Brand.white
                foot.shadowColor = Brand.rgb(0); foot.shadowOpacity = 0.35; foot.shadowRadius = 9; foot.shadowOffset = CGSize(width: 0, height: 4)
                let cap = CALayer(); cap.frame = CGRect(x: 0, y: 5, width: w, height: 57); cap.cornerRadius = 12; cap.backgroundColor = Brand.ink; cap.borderWidth = 1.5; cap.borderColor = Brand.white
                let t = CATextLayer(); t.contentsScale = Brand.scale; t.alignmentMode = .center; t.frame = CGRect(x: 0, y: 9, width: w, height: 34)
                t.string = NSAttributedString(string: n, attributes: [.font: Brand.font(24, bold: true), .foregroundColor: NSColor.white])
                let bar = CALayer(); bar.anchorPoint = CGPoint(x: 0, y: 0.5); bar.bounds = CGRect(x: 0, y: 0, width: w - 24, height: 4); bar.position = CGPoint(x: 12, y: 48); bar.cornerRadius = 2; bar.backgroundColor = Brand.white
                cap.addSublayer(t); cap.addSublayer(bar); k.addSublayer(foot); k.addSublayer(cap)
                still { root.insertSublayer(k, below: plane) }
                heldCaps[n] = k
            }
            if isNew { k.spring("transform.scale", to: 1.0, from: 0.7, damping: 20, stiffness: 460); k.ease("opacity", to: Float(1), from: Float(0), 0.06) }
            if let bar = k.sublayers?.last?.sublayers?.last {
                bar.removeAnimation(forKey: "drain")
                if let until, until.timeIntervalSinceNow > 0.05 {
                    let a = CABasicAnimation(keyPath: "bounds.size.width"); a.fromValue = bar.bounds.width; a.toValue = 0; a.duration = until.timeIntervalSinceNow; a.fillMode = .forwards; a.isRemovedOnCompletion = false
                    bar.add(a, forKey: "drain")
                }
            }
        }
    }

    // MARK: scroll

    func scroll(_ dir: String, in area: CGRect) {
        let r = area.isEmpty ? stage.usable : area.intersection(CGRect(origin: .zero, size: size))
        let flat = dir == "left" || dir == "right", back = dir == "up" || dir == "left"
        let b = CALayer(); b.bounds = CGRect(x: 0, y: 0, width: 46, height: 168); b.cornerRadius = 12; b.masksToBounds = true
        b.backgroundColor = Brand.ink; b.borderWidth = 1.5; b.borderColor = Brand.white
        b.position = flat ? CGPoint(x: r.midX, y: r.maxY - 60) : CGPoint(x: r.maxX - 52, y: r.midY)
        for i in 0..<4 {
            let p = CGMutablePath(); p.move(to: CGPoint(x: 13, y: back ? 11 : 0)); p.addLine(to: CGPoint(x: 23, y: back ? 0 : 11)); p.addLine(to: CGPoint(x: 33, y: back ? 11 : 0))
            let l = CAShapeLayer(); l.path = p; l.fillColor = nil; l.strokeColor = Brand.white; l.lineWidth = 5; l.lineCap = .round; l.lineJoin = .round
            l.position = CGPoint(x: 0, y: CGFloat(i) * 46 + 6); b.addSublayer(l)
            let m = CABasicAnimation(keyPath: "transform.translation.y"); m.fromValue = back ? 46 : -46; m.toValue = 0; m.duration = 0.2; m.repeatCount = 4; l.add(m, forKey: "run")
        }
        if flat { b.setValue(-Double.pi / 2, forKeyPath: "transform.rotation.z") }
        still { root.insertSublayer(b, below: plane) }
        b.ease("opacity", to: Float(1), from: Float(0), 0.08)
        b.fadeAway(0.2, delay: 0.75)
    }

    // MARK: apps, pages, windows

    /// The app's icon jumps out of the card to the middle of the screen.
    func launch(_ icon: NSImage?) {
        iconLayer?.fadeAway(0.1)
        guard let icon, !Brand.calm else { iconLayer = nil; return }
        let g = CALayer(); g.bounds = CGRect(x: 0, y: 0, width: 148, height: 148)
        let door = CALayer(); door.frame = g.bounds; door.cornerRadius = 12; door.backgroundColor = Brand.red; door.borderWidth = 3; door.borderColor = Brand.white
        door.shadowColor = Brand.rgb(0); door.shadowOpacity = 0.4; door.shadowRadius = 26; door.shadowOffset = CGSize(width: 0, height: 12)
        let i = CALayer(); i.contents = Brand.picture(icon); i.frame = CGRect(x: 14, y: 14, width: 120, height: 120); i.contentsGravity = .resizeAspect
        g.addSublayer(door); g.addSublayer(i)
        let from = hud?.visible == true ? hud!.hangar : CGPoint(x: size.width / 2, y: size.height), to = CGPoint(x: stage.usable.midX, y: stage.usable.midY)
        g.position = to
        still { root.addSublayer(g) }
        g.spring("position", to: NSValue(point: to), from: NSValue(point: from), damping: 24, stiffness: 300)
        g.spring("transform.scale", to: 1.0, from: 0.25, damping: 18, stiffness: 300)
        door.spring("transform.rotation.z", to: 0.0, from: -0.7, damping: 15, stiffness: 220)
        iconLayer = g; iconAt = Date()
        after(3) { [weak self, weak g] in if let g, self?.iconLayer === g { self?.iconLayer = nil; g.fadeAway(0.2) } }
    }

    /// The app is there: the icon opens into its window.
    func landed(_ frame: CGRect?) {
        guard let g = iconLayer else { return }
        let d = max(0, 0.36 - Date().timeIntervalSince(iconAt))
        let f = frame.flatMap { $0.width > 80 ? $0 : nil }
        iconLayer = nil
        after(d) { [weak self] in
            g.ease("transform.scale", to: 1.5, 0.22); g.fadeAway(0.2)
            if let self, let f { self.outline(CGRect(x: g.position.x - 74, y: g.position.y - 74, width: 148, height: 148), f) }
        }
    }

    /// A white and red outline slides from one frame to another.
    func outline(_ a: CGRect, _ b: CGRect) {
        for (w, c, fill) in [(9.0, Brand.white, Brand.rgb(0xFFFFFF, 0.16)), (4.0, Brand.red, Brand.rgb(0, 0))] {
            let l = CALayer(); l.borderWidth = w; l.borderColor = c; l.cornerRadius = 12; l.backgroundColor = fill
            l.bounds = CGRect(origin: .zero, size: b.size); l.position = CGPoint(x: b.midX, y: b.midY)
            if w < 9 { l.bounds = CGRect(x: 0, y: 0, width: b.width - 5, height: b.height - 5); l.cornerRadius = 10 }
            still { root.insertSublayer(l, below: plane) }
            l.spring("position", to: NSValue(point: l.position), from: NSValue(point: CGPoint(x: a.midX, y: a.midY)), damping: 25, stiffness: 280)
            l.spring("bounds.size", to: NSValue(size: l.bounds.size), from: NSValue(size: a.size), damping: 25, stiffness: 280)
            l.fadeAway(0.28, delay: 0.42)
        }
    }

    /// The address writes itself, and a line runs along the top of the window until the page is there.
    func page(_ host: String, in frame: CGRect) {
        let f = frame.isEmpty ? stage.usable : frame
        ribbon(host, glyph: "globe", hold: 0.8, at: CGPoint(x: f.midX, y: f.minY + 92))
        pageDone()
        let l = CALayer(); l.frame = CGRect(x: f.minX, y: f.minY, width: f.width, height: 7); l.masksToBounds = true; l.cornerRadius = 3.5; l.backgroundColor = Brand.white
        let run = CALayer(); run.backgroundColor = Brand.red; run.cornerRadius = 2.5; run.frame = CGRect(x: 0, y: 1, width: f.width * 0.34, height: 5)
        l.addSublayer(run)
        let a = CABasicAnimation(keyPath: "position.x"); a.fromValue = -f.width * 0.2; a.toValue = f.width * 1.2; a.duration = 0.8; a.repeatCount = .infinity
        run.add(a, forKey: "run")
        still { root.insertSublayer(l, below: plane) }
        l.ease("opacity", to: Float(1), from: Float(0), 0.1)
        pageLine = l
        after(5) { [weak self, weak l] in if let l, self?.pageLine === l { self?.pageDone() } }
    }
    func pageDone() { pageLine?.fadeAway(0.25); pageLine = nil }

    /// A band of light goes once over what Tayyar reads.
    func scan(_ frame: CGRect) {
        let f = (frame.isEmpty ? stage.usable : frame).intersection(CGRect(origin: .zero, size: size))
        guard f.width > 40, f.height > 40, !Brand.calm else { return }
        let w = CALayer(); w.frame = f; w.masksToBounds = true; w.cornerRadius = 10
        let g = CAGradientLayer(); g.colors = [Brand.rgb(0xB80000, 0), Brand.rgb(0xB80000, 0.3)]; g.startPoint = CGPoint(x: 0.5, y: 0); g.endPoint = CGPoint(x: 0.5, y: 1)
        g.bounds = CGRect(x: 0, y: 0, width: f.width, height: 150); g.position = CGPoint(x: f.width / 2, y: f.height + 80)
        let e = CALayer(); e.frame = CGRect(x: 0, y: 145, width: f.width, height: 5); e.backgroundColor = Brand.white; g.addSublayer(e)
        w.addSublayer(g)
        still { root.insertSublayer(w, below: plane) }
        g.ease("position.y", to: f.height + 80, from: -75.0, 0.55, .easeInEaseOut)
        w.fadeAway(0.1, delay: 0.52)
        lock(f.insetBy(dx: 14, dy: 14), hold: 0.5)
    }

    // MARK: the frame around the screen while it works

    private func buildEdges() {
        let on = edges.first.map { $0.opacity > 0 } ?? false
        edges.forEach { $0.removeFromSuperlayer() }; edges = []
        let t: CGFloat = 5, w = size.width, h = size.height
        for i in 0..<4 {
            let e = CALayer(); e.masksToBounds = true; e.backgroundColor = Brand.red; e.opacity = 0
            e.frame = [CGRect(x: 0, y: 0, width: w, height: t), CGRect(x: w - t, y: 0, width: t, height: h), CGRect(x: 0, y: h - t, width: w, height: t), CGRect(x: 0, y: 0, width: t, height: h)][i]
            // A white light runs once around the screen, edge after edge.
            let flat = i % 2 == 0, len = (flat ? w : h) * 0.4
            let g = CAGradientLayer(); g.colors = [Brand.rgb(0xFFFFFF, 0), Brand.white, Brand.rgb(0xFFFFFF, 0)]
            g.startPoint = flat ? CGPoint(x: 0, y: 0.5) : CGPoint(x: 0.5, y: 0); g.endPoint = flat ? CGPoint(x: 1, y: 0.5) : CGPoint(x: 0.5, y: 1)
            g.bounds = CGRect(x: 0, y: 0, width: flat ? len : t, height: flat ? t : len)
            g.position = flat ? CGPoint(x: -len, y: t / 2) : CGPoint(x: t / 2, y: -len)
            e.addSublayer(g)
            still { root.insertSublayer(e, at: 0) }
            edges.append(e)
        }
        if on { working(true) }
    }

    private func goHome() {
        guard flying else { return }
        flying = false
        if let h = hud, h.visible, !Brand.calm {
            plane.ease("position", to: NSValue(point: h.hangar), 0.26, .easeIn)
            plane.ease("transform.scale", to: 0.3, 0.26, .easeIn)
        }
        plane.ease("opacity", to: Float(0), 0.1, delay: 0.18)
    }

    func working(_ on: Bool) {
        for (i, e) in edges.enumerated() {
            guard let g = e.sublayers?.first else { continue }
            let flat = i % 2 == 0
            if on {
                if g.animation(forKey: "loop position") == nil {
                    let long = flat ? size.width : size.height, len = long * 0.4
                    var a = -len / 2, b = long + len / 2
                    if i >= 2 { swap(&a, &b) }
                    func p(_ v: CGFloat) -> NSValue { NSValue(point: flat ? CGPoint(x: v, y: 2.5) : CGPoint(x: 2.5, y: v)) }
                    let s = Double(i) / 4
                    g.loop("position", [p(a), p(a), p(b), p(b)], 2.6, times: [0, s, min(1, s + 0.36), 1].map { NSNumber(value: $0) }, linear: true)
                }
                e.ease("opacity", to: Float(1), 0.25)
            } else {
                e.ease("opacity", to: Float(0), 0.4)
                after(0.45) { if e.opacity == 0 { g.removeAllAnimations() } }
            }
        }
        if !on {
            pageDone()
            if let g = iconLayer { iconLayer = nil; g.fadeAway(0.2) }
            guard flying else { return }
            // A short task can end while the plane is still on its way: it lands first, and then flies home.
            let trip = trips
            after(max(0, landsAt + 0.3 - CACurrentMediaTime())) { [weak self] in if let self, self.trips == trip { self.goHome() } }
        }
    }

    // MARK: ink

    /// While the user talks, they can draw on the screen with the mouse or trackpad to point at things.
    func penEnabled(_ on: Bool) {
        guard let view = stage.view, on != view.penOn else { return }
        stage.panel?.ignoresMouseEvents = !on
        view.penOn = on
        if on { NSCursor.crosshair.push() } else if view.cursorPushed { NSCursor.pop() }
        view.cursorPushed = on
    }

    func clearInk(after s: Double = 0) {
        guard let view = stage.view else { return }
        let layers = view.inkLayers
        view.inkLayers = []; view.strokes = []
        for l in layers { l.fadeAway(0.5, delay: s) }
    }

    // MARK: marks Claude draws

    enum Shape: String { case circle, arrow, underline, text }

    /// Claude points something out: a hand-drawn circle, arrow or underline, and an optional note. Fades after 8 s.
    func mark(_ shape: Shape, rect: CGRect, text: String?) {
        let path = CGMutablePath()
        switch shape {
        case .circle:
            // A slightly loose, hand-drawn ellipse that overshoots its start.
            let c = CGPoint(x: rect.midX, y: rect.midY), rx = rect.width / 2 + 12, ry = rect.height / 2 + 10
            for i in 0...64 {
                let t = Double(i) / 64 * 2.15 * .pi - 0.3
                let wob = 1 + 0.035 * sin(t * 3)
                let q = CGPoint(x: c.x + rx * wob * cos(t), y: c.y + ry * wob * sin(t))
                i == 0 ? path.move(to: q) : path.addLine(to: q)
            }
        case .underline:
            path.move(to: CGPoint(x: rect.minX - 4, y: rect.maxY + 6))
            path.addQuadCurve(to: CGPoint(x: rect.maxX + 4, y: rect.maxY + 4), control: CGPoint(x: rect.midX, y: rect.maxY + 10))
        case .arrow:
            let tip = CGPoint(x: rect.midX, y: rect.midY)
            path.move(to: CGPoint(x: tip.x - 120, y: tip.y + 90))
            path.addQuadCurve(to: tip, control: CGPoint(x: tip.x - 100, y: tip.y + 10))
            path.move(to: CGPoint(x: tip.x - 22, y: tip.y - 2)); path.addLine(to: tip); path.addLine(to: CGPoint(x: tip.x - 8, y: tip.y + 20))
        case .text:
            break
        }
        var group: [CALayer] = []
        if shape != .text {
            for l in Brand.cased(path, 5) {
                l.ease("strokeEnd", to: 1.0, from: 0.0, 0.45, .easeInEaseOut)
                still { root.insertSublayer(l, below: plane) }
                group.append(l)
            }
        }
        if let text, !text.isEmpty {
            let font = Brand.font(17, bold: true), rtl = Brand.rtl(text) ?? false
            let p = Words.plan(text, font, width: 320, rtl: rtl), h = CGFloat(min(4, p.lines)) * Words.lineHeight(font)
            let box = CALayer(); box.backgroundColor = Brand.ink; box.cornerRadius = 10; box.borderColor = Brand.rgb(0xFFFFFF, 0.5); box.borderWidth = 1
            let w = p.width + 28
            var x = rect.maxX + 24
            if x + w > size.width - 10 { x = max(10, rect.minX - w - 24) }
            box.frame = CGRect(x: x, y: min(size.height - h - 30, max(10, rect.midY - h / 2 - 9)), width: w, height: h + 18)
            let t = Words(); t.layer.anchorPoint = .zero; t.layer.frame = CGRect(x: 6, y: 9, width: p.width + 16, height: h); t.layer.bounds.origin.x = -8
            t.set(text, font, Brand.white, width: p.width, maxLines: 4, rtl: rtl, plan: p)
            box.addSublayer(t.layer)
            still { root.insertSublayer(box, below: plane) }
            box.spring("transform.scale", to: 1.0, from: 0.6, damping: 18, stiffness: 320)
            group.append(box)
        }
        for l in group { l.fadeAway(0.5, delay: 8) }
    }
}

/// The overlay's view. With the pen on, it takes mouse drags and draws ink.
final class InkView: NSView {
    var root: CALayer?
    var penOn = false
    var cursorPushed = false
    var strokes: [[CGPoint]] = []
    var inkLayers: [CALayer] = []
    var current: [CGPoint] = []
    var currentLayers: [CAShapeLayer] = []

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func topLeft(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: p.x, y: bounds.height - p.y)
    }

    override func mouseDown(with e: NSEvent) {
        guard penOn, let root else { return }
        current = [topLeft(e)]
        currentLayers = Brand.cased(CGMutablePath(), 5)
        currentLayers.forEach { root.addSublayer($0) }
        inkLayers.append(contentsOf: currentLayers)
    }

    override func mouseDragged(with e: NSEvent) {
        guard penOn, !currentLayers.isEmpty else { return }
        current.append(topLeft(e))
        let path = CGMutablePath(); path.addLines(between: current)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for l in currentLayers { l.path = path }
        CATransaction.commit()
    }

    override func mouseUp(with e: NSEvent) {
        guard penOn, !currentLayers.isEmpty else { return }
        if current.count > 1 { strokes.append(current) }
        current = []; currentLayers = []
    }
}

/// Draws the user's ink onto a screenshot, so Claude sees what they pointed at.
func drawInk(_ strokes: [[CGPoint]], on img: CGImage, region: CGRect) -> CGImage {
    guard !strokes.isEmpty else { return img }
    let w = img.width, h = img.height
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return img }
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    let sx = CGFloat(w) / region.width, sy = CGFloat(h) / region.height
    ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)       // top-left origin
    ctx.setLineCap(.round); ctx.setLineJoin(.round)
    for s in strokes {
        let pts = s.map { CGPoint(x: ($0.x - region.minX) * sx, y: ($0.y - region.minY) * sy) }
        for (lw, white) in [(10.0, 0.05), (5.0, 1.0)] {
            ctx.setStrokeColor(CGColor(gray: white, alpha: 1))
            ctx.setLineWidth(lw * sx)
            ctx.beginPath(); ctx.addLines(between: pts); ctx.strokePath()
        }
    }
    return ctx.makeImage() ?? img
}
