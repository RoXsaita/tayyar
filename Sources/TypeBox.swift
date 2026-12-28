import AppKit
import QuartzCore

/// The card to type a request. It stands where the talking card stands, in the middle of the screen, but light:
/// dark card = your voice, light card = your keys. It grows with the text, turns around for Arabic,
/// and when you press Return it becomes the dark card that does the work.
@MainActor final class TypeBox: NSObject, NSTextViewDelegate {
    final class KeyPanel: NSPanel { override var canBecomeKey: Bool { true } }
    final class Flat: NSView { override var isFlipped: Bool { true } }
    /// The red tile that sends. It takes a click without making the app active.
    final class Go: NSView {
        var press: (() -> Void)?
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
        override func mouseDown(with e: NSEvent) { press?() }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    }

    private(set) var panel: KeyPanel?
    private let slab = Flat(), text = NSTextView(), scroll = NSScrollView(), go = Go(), foot = CALayer(), hint = CATextLayer(), app = CALayer()
    private let W: CGFloat = 560, margin: CGFloat = 60
    private var top: CGFloat = 0
    private var back = -1, draft = ""
    var onSubmit: ((String) -> Void)?
    var past: () -> [String] = { [] }          // the last requests, newest first
    var isOpen: Bool { panel?.isVisible == true }

    private func build() -> KeyPanel {
        let p = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: W + margin * 2, height: 400), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .screenSaver; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.appearance = NSAppearance(named: .aqua)
        let v = Flat(); v.wantsLayer = true; p.contentView = v
        slab.wantsLayer = true
        if let l = slab.layer {
            l.backgroundColor = Brand.paper; l.cornerRadius = 12; l.borderWidth = 1; l.borderColor = Brand.line
            l.shadowColor = Brand.rgb(0); l.shadowOpacity = 0.4; l.shadowRadius = 26; l.shadowOffset = CGSize(width: 0, height: -12); l.masksToBounds = false
        }
        v.addSubview(slab)
        text.isRichText = false; text.drawsBackground = false; text.delegate = self; text.allowsUndo = true
        text.textColor = NSColor(cgColor: Brand.ink); text.insertionPointColor = NSColor(cgColor: Brand.red) ?? .red
        text.textContainerInset = .zero; text.textContainer?.lineFragmentPadding = 0
        text.isVerticallyResizable = true; text.textContainer?.widthTracksTextView = true
        text.isAutomaticQuoteSubstitutionEnabled = false; text.isAutomaticDashSubstitutionEnabled = false
        text.selectedTextAttributes = [.backgroundColor: NSColor(cgColor: Brand.rgb(0xB80000, 0.22))!]
        scroll.drawsBackground = false; scroll.hasVerticalScroller = false; scroll.documentView = text
        slab.addSubview(scroll)
        go.wantsLayer = true; go.layer?.backgroundColor = Brand.red; go.layer?.cornerRadius = 10
        let plane = Brand.planeLayer(34, Brand.white); plane.isGeometryFlipped = false; plane.position = CGPoint(x: 28, y: 28); go.layer?.addSublayer(plane)
        go.press = { [weak self] in self?.submit() }
        slab.addSubview(go)
        for l in [hint, app] { l.contentsScale = Brand.scale; slab.layer?.addSublayer(l) }
        foot.backgroundColor = Brand.line; slab.layer?.addSublayer(foot)
        panel = p
        return p
    }

    private var font: NSFont { Brand.font(text.string.count > 90 ? 19 : 25, bold: true) }

    func add(_ c: String) { text.insertText(c, replacementRange: text.selectedRange()) }

    /// Builds the card ahead, so it opens at once.
    func warm() { if panel == nil { _ = build(); lay() } }

    func toggle() { isOpen ? close() : open() }

    /// `start`: the letters that opened the card.
    func open(_ start: String = "") {
        let p = panel ?? build()
        back = -1
        let front = NSWorkspace.shared.frontmostApplication
        app.contents = front?.icon.flatMap { Brand.picture($0) }
        name = front?.localizedName ?? ""
        text.string = start
        text.setSelectedRange(NSRange(location: (start as NSString).length, length: 0))
        guard let s = NSScreen.screens.first else { return }
        let u = s.visibleFrame
        top = u.midY + 66
        p.setFrame(NSRect(x: (u.midX - W / 2 - margin).rounded(), y: top - 400 + margin, width: W + margin * 2, height: 400), display: false)
        lay()
        p.alphaValue = 1
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(text)
        if !Brand.calm, let l = slab.layer {
            let c = CGPoint(x: slab.bounds.midX, y: slab.bounds.midY)
            func at(_ k: CGFloat) -> CATransform3D { CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-c.x, -c.y, 0), CATransform3DMakeScale(k, k, 1)), CATransform3DMakeTranslation(c.x, c.y, 0)) }
            let a = CASpringAnimation(keyPath: "transform"); a.fromValue = NSValue(caTransform3D: at(0.8)); a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            a.damping = 20; a.stiffness = 420; a.duration = a.settlingDuration
            l.add(a, forKey: "pop"); l.ease("opacity", to: Float(1), from: Float(0), 0.1)
        }
    }
    private var name = ""

    func close() { panel?.orderOut(nil) }

    /// Places everything for the text as it is now.
    private func lay() {
        guard let p = panel else { return }
        let rtl = Brand.rtl(text.string) ?? false, tile: CGFloat = 56, pad: CGFloat = 18
        let tw = W - pad * 3 - tile
        text.font = font
        text.alignment = rtl ? .right : .left
        text.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
        text.frame.size.width = tw
        text.layoutManager?.ensureLayout(for: text.textContainer!)
        let used = max(font.boundingRectForFont.height * 0.9, text.layoutManager!.usedRect(for: text.textContainer!).height)
        let lines = min(used, 190), h = max(tile, lines) + pad * 2 + 38
        slab.frame = NSRect(x: margin, y: margin, width: W, height: h)
        if p.frame.height != h + margin * 2 { p.setFrame(NSRect(x: p.frame.minX, y: top - h - margin, width: W + margin * 2, height: h + margin * 2), display: true) }
        scroll.frame = NSRect(x: rtl ? pad * 2 + tile : pad + 2, y: pad + max(0, (tile - lines) / 2), width: tw, height: lines)
        go.frame = NSRect(x: rtl ? pad : W - pad - tile, y: pad + (max(tile, lines) - tile), width: tile, height: tile)
        still {
            let y = h - 38
            foot.frame = CGRect(x: 0, y: y, width: W, height: 1)
            app.frame = CGRect(x: pad, y: y + 9, width: 20, height: 20)
            let say = NSMutableAttributedString(string: name.isEmpty ? "" : "In \(name)", attributes: [.font: Brand.font(13, bold: true), .foregroundColor: NSColor(cgColor: Brand.ink)!])
            say.append(NSAttributedString(string: "      ↩ go      ↑ last request      esc close", attributes: [.font: Brand.font(13), .foregroundColor: NSColor(cgColor: Brand.soft)!]))
            hint.string = say
            hint.frame = CGRect(x: pad + 28, y: y + 9, width: W - pad * 2 - 28, height: 22)
        }
        text.needsDisplay = true
        place.stringValue = text.string.isEmpty ? "What should Tayyar do?" : ""
        if place.superview == nil { place.textColor = NSColor(cgColor: Brand.rgb(0x46433D, 0.75)); place.font = Brand.font(25, bold: true); slab.addSubview(place, positioned: .below, relativeTo: scroll) }
        place.frame = NSRect(x: pad, y: scroll.frame.minY, width: tw, height: 40)
    }
    private let place = NSTextField(labelWithString: "")

    private func submit() {
        let t = text.string.trimmingCharacters(in: .whitespacesAndNewlines)
        close()
        if !t.isEmpty { onSubmit?(t) }
    }

    func textDidChange(_ n: Notification) { back = -1; lay() }

    func textView(_ v: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)): submit(); return true
        case #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): v.insertText("\n", replacementRange: v.selectedRange()); return true
        case #selector(NSResponder.cancelOperation(_:)): close(); return true
        case #selector(NSResponder.moveUp(_:)) where text.string.isEmpty || back >= 0: recall(back + 1); return true
        case #selector(NSResponder.moveDown(_:)) where back >= 0: recall(back - 1); return true
        default: return false
        }
    }

    /// An earlier request comes back, to send again or to correct a wrong word.
    private func recall(_ i: Int) {
        let all = past()
        guard i < all.count else { return }
        back = i
        text.string = i < 0 ? "" : all[i]
        text.setSelectedRange(NSRange(location: (text.string as NSString).length, length: 0))
        lay()
    }

    /// The card as a picture, for the film and for checks.
    func picture(_ s: String, app a: NSImage?, name n: String) -> (CGImage, CGSize)? {
        let p = panel ?? build()
        text.string = s; app.contents = a.flatMap { Brand.picture($0) }; name = n
        lay(); p.contentView?.layoutSubtreeIfNeeded()
        guard let v = p.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
        v.cacheDisplay(in: v.bounds, to: r)
        return r.cgImage.map { ($0, v.bounds.size) }
    }
}

/// After a tap on the talk key you can talk or type. This invisible panel takes the first letter and opens the typing card with it.
@MainActor final class FirstKey {
    final class Catch: NSPanel {
        var got: ((String) -> Void)?
        override var canBecomeKey: Bool { true }
        override func keyDown(with e: NSEvent) {
            guard e.modifierFlags.isDisjoint(with: [.command, .control]), let c = e.characters, let u = c.unicodeScalars.first,
                  u.value > 32, u.value != 127, !(0xF700...0xF8FF).contains(u.value) else { return }
            got?(c)
        }
    }
    private var panel: Catch?
    func arm(_ f: @escaping (String) -> Void) {
        let p = panel ?? {
            let p = Catch(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.level = .statusBar; p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel = p; return p
        }()
        p.got = { [weak self] c in f(c); self?.disarm() }
        p.makeKeyAndOrderFront(nil)
    }
    func disarm() { if panel?.isVisible == true { panel?.orderOut(nil) } }
}

/// A click on the pill of an open session opens the typing card. The clear window lies over the pill only, and only while nothing runs.
@MainActor final class PillClick {
    final class Catch: NSView {
        var press: (() -> Void)?
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
        override func mouseDown(with e: NSEvent) { press?() }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }
    }
    var click: (() -> Void)?
    private var panel: NSPanel?
    func on(_ r: CGRect) {
        guard let s = NSScreen.screens.first else { return }
        let f = NSRect(x: r.minX, y: s.frame.height - r.maxY, width: r.width, height: r.height)
        let p = panel ?? {
            let p = NSPanel(contentRect: f, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.level = .screenSaver; p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.ignoresMouseEvents = false
            let v = Catch(); v.press = { [weak self] in self?.click?() }; p.contentView = v
            panel = p; return p
        }()
        if p.frame != f { p.setFrame(f, display: false) }
        if !p.isVisible { p.orderFrontRegardless() }
    }
    func off() { if panel?.isVisible == true { panel?.orderOut(nil) } }
}
