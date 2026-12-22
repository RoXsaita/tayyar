import AppKit
import QuartzCore

/// The caption pill at the bottom centre: a living orb on the left (listening, working, countdown, done)
/// and two lines of text (what Tayyar does, and what it heard). Click-through, never takes focus.
/// It stays out of the screenshots Claude sees, but shows in normal screen recordings.
/// States are told apart by shape and motion, not by colour.
@MainActor final class HUD {
    enum State { case ready, listening, working, countdown, done, stopped, ask }

    let headless: Bool
    var panel: NSPanel?
    let title = NSTextField(labelWithString: "")
    let body = NSTextField(labelWithString: "")
    let orb = CALayer()
    let core = CAShapeLayer()       // listening: a dot that follows your voice
    let ring = CAShapeLayer()       // working: a spinning comet ring; countdown: a draining ring
    let spinner = CAGradientLayer()
    let mark = CAShapeLayer()       // done: a tick; stopped: a square
    var state: State = .ready
    var hideWork: DispatchWorkItem?
    var countdownSeconds = 3.0
    let W: CGFloat = 660, H: CGFloat = 74

    init(headless: Bool = false) {
        self.headless = headless
        guard !headless else { return }
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: W, height: H),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.ignoresMouseEvents = true
        p.hasShadow = false       // the system shadow of a clear window shows square corners
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.appearance = NSAppearance(named: .vibrantDark)
        let v = NSView(frame: NSRect(x: 0, y: 0, width: W, height: H))
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(white: 0.07, alpha: 0.95).cgColor       // solid, so the words are easy to read over any window
        v.layer?.cornerRadius = H / 2; v.layer?.masksToBounds = true
        v.layer?.borderWidth = 1; v.layer?.borderColor = NSColor(white: 1, alpha: 0.22).cgColor
        p.contentView = v

        // Orb
        let d: CGFloat = 44
        orb.frame = CGRect(x: 16, y: (H - d) / 2, width: d, height: d)
        v.autoresizingMask = [.width, .height]
        v.layer?.addSublayer(orb)
        core.path = CGPath(ellipseIn: CGRect(x: -9, y: -9, width: 18, height: 18), transform: nil)
        core.position = CGPoint(x: d / 2, y: d / 2)
        core.fillColor = NSColor.white.cgColor
        core.shadowColor = NSColor.white.cgColor; core.shadowOpacity = 0.9; core.shadowRadius = 8; core.shadowOffset = .zero
        orb.addSublayer(core)
        ring.path = CGPath(ellipseIn: CGRect(x: 3, y: 3, width: d - 6, height: d - 6), transform: nil)
        ring.fillColor = nil; ring.strokeColor = NSColor.white.cgColor; ring.lineWidth = 3.5; ring.lineCap = .round
        ring.frame = orb.bounds
        ring.transform = CATransform3DMakeRotation(.pi / 2, 0, 0, 1)
        orb.addSublayer(ring)
        spinner.type = .conic
        spinner.frame = orb.bounds
        spinner.startPoint = CGPoint(x: 0.5, y: 0.5); spinner.endPoint = CGPoint(x: 0.5, y: 0)
        spinner.colors = [NSColor(white: 1, alpha: 0).cgColor, NSColor(white: 1, alpha: 1).cgColor]
        let sm = CAShapeLayer()
        sm.path = CGPath(ellipseIn: CGRect(x: 3, y: 3, width: d - 6, height: d - 6), transform: nil)
        sm.fillColor = nil; sm.strokeColor = NSColor.white.cgColor; sm.lineWidth = 4
        spinner.mask = sm
        orb.addSublayer(spinner)
        mark.frame = orb.bounds
        mark.fillColor = nil; mark.strokeColor = NSColor.white.cgColor; mark.lineWidth = 3.5
        mark.lineCap = .round; mark.lineJoin = .round
        orb.addSublayer(mark)

        title.font = .systemFont(ofSize: 16, weight: .semibold)
        title.textColor = .white
        title.lineBreakMode = .byWordWrapping
        title.maximumNumberOfLines = 5
        title.cell?.truncatesLastVisibleLine = true
        title.preferredMaxLayoutWidth = W - 102
        body.font = .systemFont(ofSize: 13.5)
        body.textColor = NSColor(white: 0.86, alpha: 1)
        body.lineBreakMode = .byTruncatingHead       // live speech: keep the newest words
        for f in [title, body] { f.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(f) }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 74),
            title.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -28),
            title.topAnchor.constraint(equalTo: v.topAnchor, constant: 15),
            body.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            body.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 3),
        ])
        panel = p
        set(.ready)
    }

    // MARK: states

    func set(_ s: State) {
        let changed = s != state
        state = s
        CATransaction.begin(); CATransaction.setDisableActions(true)
        core.opacity = s == .listening ? 1 : 0
        spinner.opacity = s == .working ? 1 : 0
        ring.opacity = s == .countdown ? 1 : 0
        mark.opacity = (s == .done || s == .stopped || s == .ready || s == .ask) ? 1 : 0
        CATransaction.commit()
        guard changed else { return }
        spinner.removeAllAnimations(); ring.removeAllAnimations(); mark.removeAllAnimations(); core.removeAllAnimations()
        switch s {
        case .listening:
            let b = CABasicAnimation(keyPath: "transform.scale")
            b.fromValue = 0.85; b.toValue = 1.1; b.duration = 0.7; b.autoreverses = true; b.repeatCount = .infinity
            core.add(b, forKey: "breathe")
        case .working:
            let r = CABasicAnimation(keyPath: "transform.rotation.z")
            r.fromValue = 0; r.toValue = -2 * Double.pi; r.duration = 0.9; r.repeatCount = .infinity
            spinner.add(r, forKey: "spin")
        case .countdown:
            let a = CABasicAnimation(keyPath: "strokeEnd")
            a.fromValue = 1; a.toValue = 0; a.duration = countdownSeconds
            ring.strokeEnd = 0
            ring.add(a, forKey: "drain")
        case .done:
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 13, y: 22)); p.addLine(to: CGPoint(x: 19.5, y: 15.5)); p.addLine(to: CGPoint(x: 31, y: 28.5))
            draw(p)
        case .stopped:
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 15, y: 15)); p.addLine(to: CGPoint(x: 29, y: 29))
            p.move(to: CGPoint(x: 29, y: 15)); p.addLine(to: CGPoint(x: 15, y: 29))
            draw(p)
        case .ask:
            // A question mark.
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 16, y: 28)); p.addCurve(to: CGPoint(x: 22, y: 18), control1: CGPoint(x: 17, y: 37), control2: CGPoint(x: 34, y: 30))
            p.move(to: CGPoint(x: 22, y: 11)); p.addLine(to: CGPoint(x: 22, y: 11.5))
            draw(p)
        case .ready:
            // A small paper plane.
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 11, y: 21)); p.addLine(to: CGPoint(x: 33, y: 31)); p.addLine(to: CGPoint(x: 25, y: 12))
            p.closeSubpath(); p.move(to: CGPoint(x: 33, y: 31)); p.addLine(to: CGPoint(x: 20, y: 19))
            draw(p)
        }
    }

    func draw(_ p: CGPath) {
        mark.path = p
        let a = CABasicAnimation(keyPath: "strokeEnd")
        a.fromValue = 0; a.toValue = 1; a.duration = 0.35
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        mark.add(a, forKey: "draw")
    }

    /// Microphone level 0...1: the listening dot grows with your voice.
    func level(_ v: Float) {
        guard state == .listening, panel?.isVisible == true else { return }
        let s = 0.75 + CGFloat(min(1, max(0, v))) * 0.9
        CATransaction.begin(); CATransaction.setAnimationDuration(0.08)
        core.setAffineTransform(CGAffineTransform(scaleX: s, y: s))
        CATransaction.commit()
    }

    // MARK: show

    func show(_ t: String, _ b: String, hideAfter: Double? = nil) {
        Log.write("hud: \(t.prefix(1))", detail: String(t.prefix(80)))
        guard let p = panel else { return }
        let first = t.first.map(String.init) ?? ""
        let s: State = ["●": .listening, "◆": .working, "▲": .countdown, "✓": .done, "✕": .stopped, "■": .stopped, "?": .ask][first] ?? .ready
        var text = t
        if ["●", "◆", "▲", "✓", "✕", "■", "✈", "?"].contains(first) { text = String(t.dropFirst()).trimmingCharacters(in: .whitespaces) }
        if text.hasPrefix("︎") { text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces) }
        title.stringValue = text
        body.stringValue = b
        set(s)
        // One line keeps the pill; a longer answer makes it taller.
        let need = text.isEmpty ? 0 : title.sizeThatFits(NSSize(width: W - 102, height: 400)).height
        let tall = max(H, need + 54)
        if abs(p.frame.height - tall) > 1 {
            p.setFrame(NSRect(x: p.frame.minX, y: p.frame.minY, width: W, height: tall), display: true)
            p.contentView?.layer?.cornerRadius = tall > H + 4 ? 26 : H / 2
            CATransaction.begin(); CATransaction.setDisableActions(true)
            orb.frame.origin.y = tall > H + 4 ? tall - 60 : (H - 44) / 2
            CATransaction.commit()
        }
        let wasHidden = !p.isVisible || p.alphaValue < 0.5
        if let scr = NSScreen.main {
            let f = scr.visibleFrame
            let target = NSPoint(x: f.midX - W / 2, y: f.minY + 28)
            if wasHidden {
                p.setFrameOrigin(NSPoint(x: target.x, y: target.y - 18))
                p.alphaValue = 0
                p.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { c in
                    c.duration = 0.28
                    c.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.1)
                    p.animator().setFrameOrigin(target)
                    p.animator().alphaValue = 1
                }
            } else {
                p.orderFrontRegardless()
            }
        }
        hideWork?.cancel()
        if let h = hideAfter {
            let w = DispatchWorkItem { [weak self] in self?.hide() }
            hideWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + h, execute: w)
        }
    }

    func hide() {
        hideWork?.cancel()
        guard let p = panel, p.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.25
            p.animator().alphaValue = 0
            p.animator().setFrameOrigin(NSPoint(x: p.frame.minX, y: p.frame.minY - 12))
        }, completionHandler: { [weak p] in
            MainActor.assumeIsolated { if (p?.alphaValue ?? 1) < 0.05 { p?.orderOut(nil) } }
        })
    }
}
