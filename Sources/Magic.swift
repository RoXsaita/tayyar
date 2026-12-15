import AppKit
import QuartzCore

/// The full-screen "magic" layer: Tayyar's own gliding arrow, click ripples, a typing bubble,
/// a soft screen-edge glow while it works, ink the user draws, and marks Claude draws.
/// Everything runs in Core Animation, so no animation ever delays an action.
/// The window is left out of the screenshots Claude sees (own app excluded), but shows in screen recordings.
/// Colours: white cores with dark halos, so marks read by lightness on any background.
@MainActor final class Magic {
    let panel: NSPanel
    let root: CALayer
    let view: InkView
    let arrow = CALayer()             // the pointer: a halo and the arrow shape, moved as one
    let arrowShape = CAShapeLayer()
    let halo = CAGradientLayer()
    let tag = CATextLayer()
    let tagBox = CALayer()
    var edges: [CAGradientLayer] = []
    var arrowShown = false
    var tagHide: DispatchWorkItem?
    var marks: [CALayer] = []
    /// Strokes the user drew, in global top-left points. Claude sees them in its screenshots.
    var strokes: [[CGPoint]] { view.strokes }
    var size: CGSize

    init() {
        let frame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1728, height: 1117)
        size = frame.size
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        view = InkView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        panel.contentView = view
        root = CALayer()
        root.frame = CGRect(origin: .zero, size: frame.size)
        root.isGeometryFlipped = true            // top-left origin, like CGEvent coordinates
        view.layer?.addSublayer(root)
        view.root = root
        buildEdges()
        buildArrow()
        panel.setFrame(frame, display: false)
        panel.orderFrontRegardless()
    }

    // MARK: arrow

    func buildArrow() {
        let p = CGMutablePath()
        // A classic pointer, tip at (0,0), about 26 pt tall.
        let raw: [(CGFloat, CGFloat)] = [(0, 0), (0, 21), (5.2, 16.2), (9, 25), (12.6, 23.5), (8.9, 14.9), (15.6, 14.9)]
        let pts = raw.map { CGPoint(x: $0.0, y: $0.1) }
        p.addLines(between: pts); p.closeSubpath()
        arrowShape.path = p
        arrowShape.fillColor = NSColor.white.cgColor
        arrowShape.strokeColor = NSColor(white: 0.05, alpha: 1).cgColor
        arrowShape.lineWidth = 1.5
        arrowShape.lineJoin = .round
        arrowShape.shadowColor = NSColor.black.cgColor
        arrowShape.shadowOpacity = 0.55
        arrowShape.shadowRadius = 4
        arrowShape.shadowOffset = CGSize(width: 0, height: 2)
        // A soft light halo around the tip, so the pointer reads on dark screens too.
        halo.type = .radial
        halo.colors = [NSColor(white: 1, alpha: 0.45).cgColor, NSColor(white: 1, alpha: 0).cgColor]
        halo.startPoint = CGPoint(x: 0.5, y: 0.5); halo.endPoint = CGPoint(x: 1, y: 1)
        halo.frame = CGRect(x: -26, y: -26, width: 60, height: 60)
        let b = CABasicAnimation(keyPath: "opacity")
        b.fromValue = 0.55; b.toValue = 1; b.duration = 0.9; b.autoreverses = true; b.repeatCount = .infinity
        halo.add(b, forKey: "pulse")
        arrow.addSublayer(halo)
        arrow.addSublayer(arrowShape)
        arrow.bounds = .zero
        arrow.anchorPoint = .zero
        arrow.opacity = 0
        arrow.setAffineTransform(CGAffineTransform(scaleX: 1.45, y: 1.45))
        root.addSublayer(arrow)

        tagBox.backgroundColor = NSColor(white: 0.06, alpha: 0.82).cgColor
        tagBox.cornerRadius = 11
        tagBox.borderColor = NSColor(white: 1, alpha: 0.35).cgColor
        tagBox.borderWidth = 1
        tagBox.opacity = 0
        tagBox.anchorPoint = .zero
        tag.fontSize = 15
        tag.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        tag.foregroundColor = NSColor.white.cgColor
        tag.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        tag.alignmentMode = .left
        tag.truncationMode = .end
        tagBox.addSublayer(tag)
        root.addSublayer(tagBox)
    }

    /// Glide the arrow to a point. Returns the travel time, so a ripple can land when the arrow arrives.
    @discardableResult
    func glide(to p: CGPoint) -> CFTimeInterval {
        let from = arrow.presentation()?.position ?? arrow.position
        let dist = hypot(p.x - from.x, p.y - from.y)
        if !arrowShown {
            arrowShown = true
            CATransaction.begin(); CATransaction.setDisableActions(true)
            arrow.position = CGPoint(x: p.x + 40, y: p.y + 60)
            CATransaction.commit()
        }
        let start = arrow.presentation()?.position ?? arrow.position
        let a = CASpringAnimation(keyPath: "position")
        a.fromValue = NSValue(point: start)
        a.toValue = NSValue(point: p)
        a.damping = 22; a.stiffness = 420; a.mass = 1; a.initialVelocity = 0
        let travel = min(0.32, max(0.12, Double(dist) / 2600))
        a.duration = a.settlingDuration
        a.speed = Float(a.settlingDuration / travel / 1.6)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        arrow.position = p
        arrow.add(a, forKey: "glide")
        arrow.opacity = 1
        CATransaction.commit()
        moveTag()
        return travel
    }

    func moveTag() {
        CATransaction.begin(); CATransaction.setAnimationDuration(0.22)
        tagBox.position = CGPoint(x: arrow.position.x + 36, y: arrow.position.y + 46)
        CATransaction.commit()
    }

    /// A short label next to the arrow: what it types or presses.
    func say(_ text: String, near p: CGPoint? = nil) {
        if let p, !arrowShown || hypot((arrow.position.x - p.x), (arrow.position.y - p.y)) > 1 { glide(to: p) }
        let font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        let w = min(440, (text as NSString).size(withAttributes: [.font: font]).width + 28)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        tag.string = text
        tagBox.bounds = CGRect(x: 0, y: 0, width: w, height: 30)
        tag.frame = CGRect(x: 14, y: 5, width: w - 28, height: 20)
        if !arrowShown { tagBox.position = CGPoint(x: size.width / 2 - w / 2, y: size.height * 0.42) }
        CATransaction.commit()
        let pop = CASpringAnimation(keyPath: "transform.scale")
        pop.fromValue = 0.85; pop.toValue = 1; pop.damping = 14; pop.stiffness = 300; pop.duration = pop.settlingDuration
        tagBox.add(pop, forKey: "pop")
        tagBox.opacity = 1
        tagHide?.cancel()
        let w2 = DispatchWorkItem { [weak self] in self?.tagBox.opacity = 0 }
        tagHide = w2
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: w2)
    }

    // MARK: clicks

    /// A ripple where the click lands, timed to the arrow's arrival.
    func ripple(at p: CGPoint, count: Int = 1, delay: CFTimeInterval = 0) {
        for i in 0..<max(1, count) {
            for (r, w, white) in [(26.0, 5.0, 0.05), (26.0, 2.4, 1.0)] {
                let c = CAShapeLayer()
                c.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2), transform: nil)
                c.fillColor = nil
                c.strokeColor = NSColor(white: white, alpha: white > 0.5 ? 0.95 : 0.5).cgColor
                c.lineWidth = w
                c.position = p
                c.opacity = 0
                root.insertSublayer(c, below: arrow)
                let g = CAAnimationGroup()
                let s = CABasicAnimation(keyPath: "transform.scale"); s.fromValue = 0.25; s.toValue = 1.5
                let o = CAKeyframeAnimation(keyPath: "opacity"); o.values = [0, 1, 0]; o.keyTimes = [0, 0.15, 1]
                g.animations = [s, o]
                g.duration = 0.55
                g.timingFunction = CAMediaTimingFunction(name: .easeOut)
                g.beginTime = CACurrentMediaTime() + delay + Double(i) * 0.12
                g.fillMode = .backwards
                c.add(g, forKey: "ripple")
                DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.8 + Double(i) * 0.12) { c.removeFromSuperlayer() }
            }
        }
        // The arrow dips when it clicks.
        let d = CAKeyframeAnimation(keyPath: "transform.scale")
        d.values = [1.45, 1.15, 1.45]; d.keyTimes = [0, 0.4, 1]; d.duration = 0.22
        d.beginTime = CACurrentMediaTime() + delay
        d.fillMode = .backwards
        arrow.add(d, forKey: "dip")
    }

    // MARK: edge glow

    func buildEdges() {
        for i in 0..<4 {
            let g = CAGradientLayer()
            g.colors = [NSColor(white: 1, alpha: 0.55).cgColor, NSColor(white: 1, alpha: 0).cgColor]
            let t: CGFloat = 26
            switch i {
            case 0: g.frame = CGRect(x: 0, y: 0, width: size.width, height: t); g.startPoint = CGPoint(x: 0.5, y: 0); g.endPoint = CGPoint(x: 0.5, y: 1)
            case 1: g.frame = CGRect(x: 0, y: size.height - t, width: size.width, height: t); g.startPoint = CGPoint(x: 0.5, y: 1); g.endPoint = CGPoint(x: 0.5, y: 0)
            case 2: g.frame = CGRect(x: 0, y: 0, width: t, height: size.height); g.startPoint = CGPoint(x: 0, y: 0.5); g.endPoint = CGPoint(x: 1, y: 0.5)
            default: g.frame = CGRect(x: size.width - t, y: 0, width: t, height: size.height); g.startPoint = CGPoint(x: 1, y: 0.5); g.endPoint = CGPoint(x: 0, y: 0.5)
            }
            g.opacity = 0
            root.addSublayer(g)
            edges.append(g)
        }
    }

    /// The soft glow around the screen while Tayyar drives. It breathes slowly.
    func working(_ on: Bool) {
        for g in edges {
            if on {
                if g.animation(forKey: "breathe") == nil {
                    let b = CABasicAnimation(keyPath: "opacity")
                    b.fromValue = 0.45; b.toValue = 1; b.duration = 1.1; b.autoreverses = true; b.repeatCount = .infinity
                    b.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    g.add(b, forKey: "breathe")
                }
                g.opacity = 0.8
            } else {
                g.removeAnimation(forKey: "breathe")
                CATransaction.begin(); CATransaction.setAnimationDuration(0.5); g.opacity = 0; CATransaction.commit()
            }
        }
        if !on {
            CATransaction.begin(); CATransaction.setAnimationDuration(0.6)
            arrow.opacity = 0; tagBox.opacity = 0
            CATransaction.commit()
            arrowShown = false
        }
    }

    // MARK: ink

    /// While the user talks, they can draw on the screen with the mouse or trackpad to point at things.
    func penEnabled(_ on: Bool) {
        guard on != view.penOn else { return }
        panel.ignoresMouseEvents = !on
        view.penOn = on
        if on { NSCursor.crosshair.push() } else if view.cursorPushed { NSCursor.pop() }
        view.cursorPushed = on
    }

    func clearInk(after: Double = 0) {
        let layers = view.inkLayers
        view.inkLayers = []; view.strokes = []
        DispatchQueue.main.asyncAfter(deadline: .now() + after) {
            CATransaction.begin(); CATransaction.setAnimationDuration(0.5)
            for l in layers { l.opacity = 0 }
            CATransaction.commit()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { for l in layers { l.removeFromSuperlayer() } }
        }
    }

    // MARK: marks Claude draws

    enum Shape: String { case circle, arrow, underline, text }

    /// Claude points something out: a hand-drawn circle, arrow or underline, and an optional note. Fades after 8 s.
    func mark(_ shape: Shape, rect: CGRect, text: String?) {
        let path = CGMutablePath()
        switch shape {
        case .circle:
            // A slightly loose, hand-drawn ellipse that overshoots its start.
            let c = CGPoint(x: rect.midX, y: rect.midY), rx = rect.width / 2 + 10, ry = rect.height / 2 + 8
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
            let tail = CGPoint(x: tip.x - 120, y: tip.y + 90)
            path.move(to: tail)
            path.addQuadCurve(to: tip, control: CGPoint(x: tip.x - 100, y: tip.y + 10))
            path.move(to: CGPoint(x: tip.x - 22, y: tip.y - 2)); path.addLine(to: tip); path.addLine(to: CGPoint(x: tip.x - 8, y: tip.y + 20))
        case .text:
            break
        }
        var group: [CALayer] = []
        if shape != .text {
            for (w, white) in [(9.0, 0.05), (4.5, 1.0)] {
                let l = CAShapeLayer()
                l.path = path; l.fillColor = nil
                l.strokeColor = NSColor(white: white, alpha: white > 0.5 ? 1 : 0.55).cgColor
                l.lineWidth = w; l.lineCap = .round; l.lineJoin = .round
                if white > 0.5 { l.shadowColor = NSColor.white.cgColor; l.shadowOpacity = 0.8; l.shadowRadius = 6; l.shadowOffset = .zero }
                let a = CABasicAnimation(keyPath: "strokeEnd")
                a.fromValue = 0; a.toValue = 1; a.duration = 0.45
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                l.add(a, forKey: "draw")
                root.insertSublayer(l, below: arrow)
                group.append(l)
            }
        }
        if let text, !text.isEmpty {
            let font = NSFont.systemFont(ofSize: 17, weight: .semibold)
            let w = min(460, (text as NSString).size(withAttributes: [.font: font]).width + 30)
            let box = CALayer()
            box.backgroundColor = NSColor(white: 0.06, alpha: 0.88).cgColor
            box.cornerRadius = 14
            box.borderColor = NSColor(white: 1, alpha: 0.6).cgColor; box.borderWidth = 1.5
            var x = rect.maxX + 16
            if x + w > size.width - 10 { x = max(10, rect.minX - w - 16) }
            box.frame = CGRect(x: x, y: max(10, rect.midY - 18), width: w, height: 36)
            let t = CATextLayer()
            t.string = text; t.font = font; t.fontSize = 17
            t.foregroundColor = NSColor.white.cgColor
            t.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
            t.frame = CGRect(x: 15, y: 7, width: w - 30, height: 22)
            t.truncationMode = .end
            box.addSublayer(t)
            let pop = CASpringAnimation(keyPath: "transform.scale")
            pop.fromValue = 0.6; pop.toValue = 1; pop.damping = 12; pop.stiffness = 260; pop.duration = pop.settlingDuration
            box.add(pop, forKey: "pop")
            root.insertSublayer(box, below: arrow)
            group.append(box)
        }
        marks.append(contentsOf: group)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            CATransaction.begin(); CATransaction.setAnimationDuration(0.6)
            for l in group { l.opacity = 0 }
            CATransaction.commit()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { for l in group { l.removeFromSuperlayer() } }
        }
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
        currentLayers = [(10.0, 0.05), (5.0, 1.0)].map { (w, white) in
            let l = CAShapeLayer()
            l.fillColor = nil
            l.strokeColor = NSColor(white: white, alpha: white > 0.5 ? 1 : 0.55).cgColor
            l.lineWidth = w; l.lineCap = .round; l.lineJoin = .round
            if white > 0.5 { l.shadowColor = NSColor.white.cgColor; l.shadowOpacity = 0.8; l.shadowRadius = 6; l.shadowOffset = .zero }
            root.addSublayer(l)
            return l
        }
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
