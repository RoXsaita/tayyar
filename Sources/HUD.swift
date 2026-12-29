import AppKit
import QuartzCore

/// What Tayyar does in one step, for the card: a glyph, a verb and its object.
struct Step {
    var glyph: String, verb: String, object = "", detail = ""
    var icon: NSImage? = nil
}

/// The card. While you talk it stands in the middle of the screen with your words.
/// When you stop, it gets small and moves to the bottom, out of the way, and shows each step.
/// States differ by place, shape, lightness and motion:
///   listening  middle, dark card, sound bars, the newest word on a red block
///   thinking   bottom, a plane flies circles in the tile
///   acting     bottom, the tile flips to the step; past steps wait in a row above the card
///   countdown  bottom, bigger, white tile with the number, white frame, a bar that drains
///   question   bottom, light tile with a question mark, then the middle card with the question on top
///   done       bottom, the card turns to paper, a tick draws itself
///   stopped    white tile with a square, the card drops
///   failed     white tile with "!", dashed frame, the card shakes
@MainActor final class HUD {
    enum State { case ready, listening, working, countdown, done, stopped, failed, ask }

    let stage: Stage?
    var headless: Bool { stage == nil }
    private(set) var state: State = .ready
    private(set) var visible = false
    var countdownSeconds = 3.0
    /// An open session: the card stays, at the bottom, and is never hidden. When nothing happens it says that Tayyar listens.
    var stay = false { didSet { if stay != oldValue { wide = 0; if stay { if state != .working || !visible { hide() } else { relayout() } } } } }
    /// The microphone is open now. The sign follows the microphone itself, and not a state of the card.
    var micOpen = false { didSet { if micOpen != oldValue { sign() } } }
    var closeHint = ""
    private let mic = CALayer()
    private func sign() {
        guard stage != nil else { return }
        if mic.sublayers == nil {
            still {
                mic.bounds = CGRect(x: 0, y: 0, width: 36, height: 36); mic.cornerRadius = 18; mic.backgroundColor = Brand.white
                mic.borderWidth = 2; mic.borderColor = Brand.ink; mic.opacity = 0
                let g = Brand.symbol("mic.fill", 17, Brand.ink); g.position = CGPoint(x: 18, y: 18); mic.addSublayer(g)
                card.addSublayer(mic)
            }
        }
        still { mic.position = CGPoint(x: size.width + 26, y: size.height / 2) }
        mic.ease("opacity", to: Float(micOpen ? 1 : 0), 0.12)
    }
    /// The place of the card on the screen, from the top left.
    var place: CGRect { CGRect(x: card.position.x - size.width / 2, y: card.position.y - size.height / 2, width: size.width, height: size.height) }
    /// Words that come while a step runs or a question waits: they go on the small line, and the card stays as it is.
    func aside(_ words: String) {
        guard !headless, visible, state != .listening else { return }
        lastSub = words; relayout()
    }
    var canType = false                // a tap started the listening, so the first letter you type opens the typing card

    private let card = CALayer(), clip = CALayer(), frameLine = CAShapeLayer(), drain = CALayer()
    private let tile = Tile()
    private let head = Words(), main = Words(), sub = CALayer()
    private let trail = CALayer()
    private var past: [CALayer] = []
    private var step: Step?
    private var size = CGSize(width: 200, height: 80)
    private var hideWork: DispatchWorkItem?
    private var wide: CGFloat = 0
    private var question = ""          // stays on the card while the user answers it
    private var waiting: String?       // a step that waits while the user talks

    init(stage: Stage? = nil) {
        self.stage = stage
        guard let stage else { return }
        card.backgroundColor = Brand.ink; card.cornerRadius = 12
        card.borderWidth = 1; card.borderColor = Brand.rgb(0xFFFFFF, 0.2)
        card.shadowColor = Brand.rgb(0x000000); card.shadowOpacity = 0.42; card.shadowRadius = 26; card.shadowOffset = CGSize(width: 0, height: 12)
        card.opacity = 0
        clip.masksToBounds = true; clip.cornerRadius = 12
        frameLine.fillColor = nil; frameLine.opacity = 0; frameLine.lineWidth = 3; frameLine.strokeColor = Brand.white
        drain.backgroundColor = Brand.white; drain.anchorPoint = CGPoint(x: 0, y: 1); drain.opacity = 0
        sub.contentsScale = Brand.scale
        for l in [drain, head.layer, main.layer, sub] { clip.addSublayer(l) }
        card.addSublayer(clip); card.addSublayer(frameLine); card.addSublayer(tile.layer)
        stage.front.addSublayer(trail); stage.front.addSublayer(card)
        for l in [head.layer, main.layer, clip, tile.layer] { l.anchorPoint = .zero }
    }

    /// The middle of the red tile on the screen: the plane takes off from here.
    var hangar: CGPoint {
        let c = card.position, t = tile.layer.frame
        return CGPoint(x: c.x - size.width / 2 + t.midX, y: c.y - size.height / 2 + t.midY)
    }
    var top: CGPoint { CGPoint(x: card.position.x, y: card.position.y - size.height / 2) }

    // MARK: what the app calls

    /// The first character picks the state, the rest is the text.
    func show(_ t: String, _ b: String, hideAfter: Double? = nil) {
        Log.write("hud: \(t.prefix(1))", detail: String(t.prefix(80)))
        guard !headless else { return }
        let marks: [String: State] = ["●": .listening, "◆": .working, "▲": .countdown, "✓": .done, "✕": .failed, "■": .stopped, "?": .ask, "✈": .ready]
        let s = marks[t.unicodeScalars.first.map(String.init) ?? ""]
        var text = s == nil ? t : String(String.UnicodeScalarView(t.unicodeScalars.dropFirst()))
        text = text.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{FE0E}\u{FE0F}")))
        present(s ?? .ready, text, b, hideAfter: hideAfter)
    }

    /// One step of the work.
    func act(_ s: Step, heard: String = "") {
        Log.write("hud: step", detail: "\(s.verb) \(s.object)".prefix(80).description)
        guard !headless, state != .listening || !visible else { return }
        if state == .working, let old = step { park(old) }
        step = s
        present(.working, s.object.isEmpty ? s.verb : "\(s.verb) \(s.object)", s.detail.isEmpty ? heard : s.detail, step: s)
    }

    /// What Claude is thinking about, in a few words, or nil for "Thinking". The newest wins, and each stays for a moment.
    /// The words are never written to the log.
    func think(_ t: String?, _ heard: String) {
        guard !headless, visible, state == .working || state == .done else { return }
        nextThought?.cancel(); nextThought = nil
        let left = step == nil && lastMain != "Thinking" ? thoughtAt.addingTimeInterval(0.7).timeIntervalSinceNow : 0
        guard left <= 0 else {
            guard t != nil else { return }                       // a real title stays until something new comes
            let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.think(t, heard) } }
            nextThought = w; DispatchQueue.main.asyncAfter(deadline: .now() + left, execute: w)
            return
        }
        let text = t ?? "Thinking"
        guard step != nil || text != lastMain, state == .working else { return }
        if let old = step { park(old); step = nil }
        thoughtAt = Date()
        let gone = Brand.calm ? nil : main.copy()
        present(.working, text, heard)
        guard let gone else { return }
        clip.addSublayer(gone)
        gone.ease("transform.translation.y", to: -6, 0.16, .easeIn); gone.fadeAway(0.16)
        main.layer.ease("transform.translation.y", to: 0, from: 6, 0.2); main.layer.ease("opacity", to: Float(1), from: Float(0), 0.2)
    }
    private var thoughtAt = Date.distantPast, nextThought: DispatchWorkItem?

    /// The words so far, live.
    func listen(_ words: String) {
        guard !headless else { return }
        present(.listening, words, "")
    }
    /// A step waits until the user has finished talking.
    func wait(_ what: String) {
        guard !headless else { return }
        waiting = what
        if state == .listening, visible { relayout() } else { let w = waiting; present(.listening, "", ""); waiting = w; relayout() }
    }
    /// Typed words: the typing card becomes this card, in the same place.
    func take(_ words: String) {
        guard !headless else { return }
        if visible { listen(words) } else { let d = pop; pop = false; present(.listening, words, ""); pop = d }
        tile.set(.dots, size: 64, rtl: Brand.rtl(words) ?? false); relayout(final: true)
    }
    private var pop = !Brand.calm
    func endListening() {
        guard state == .listening, visible else { return }
        tile.set(.dots, size: tile.size, rtl: false)
        relayout(final: true)
    }

    func level(_ v: Float) { if state == .listening, visible { tile.level(CGFloat(v)) } }

    func hide() {
        hideWork?.cancel(); question = ""; waiting = nil
        guard !headless else { return }
        if stay { step = nil; clearTrail(); present(.listening, "", ""); return }
        guard visible else { return }
        visible = false; step = nil
        clearTrail()
        let y = card.position.y
        card.ease("opacity", to: Float(0), 0.18, .easeIn)
        card.ease("transform.scale", to: 0.94, 0.18, .easeIn)
        card.ease("position.y", to: y + 14, 0.18, .easeIn)
        after(0.2) { [weak self] in if let s = self, !s.visible { s.tile.set(.empty, size: s.tile.size, rtl: false) } }
    }

    // MARK: drawing

    private var lastMain = "", lastSub = "", wasEmpty = false

    /// A long task from a script: the card shows the start of it only.
    var brief = false
    static func short(_ t: String) -> String { let l = t.split(whereSeparator: \.isNewline).joined(separator: " "); return l.count > 70 ? l.prefix(66).trimmingCharacters(in: .whitespaces) + " …" : l }
    private func present(_ s: State, _ text: String, _ under: String, hideAfter: Double? = nil, step st: Step? = nil) {
        let text = brief && s == .listening ? HUD.short(text) : text, under = brief ? HUD.short(under) : under
        nextThought?.cancel(); nextThought = nil              // everything else wins over a title that waits
        guard let stage else { return }
        let old = state, first = !visible
        let changed = s != old || first
        state = s; visible = true
        if s != .working { step = nil; if s != .countdown { clearTrail(into: s == .done) } }
        if s == .ask { question = text }
        if s != .listening && s != .ask { question = "" }
        if s != .listening { waiting = nil }

        // The tile
        let big: CGFloat = s == .countdown ? 76 : s == .listening && !stay ? 64 : 52
        let rtl = Brand.rtl(text.isEmpty ? under : text) ?? false
        switch s {
        case .listening: tile.set(.bars, size: big, rtl: rtl)
        case .working:
            if let st { tile.set(st.icon.map { .icon($0) } ?? .symbol(st.glyph), size: big, rtl: rtl) } else { tile.set(.orbit, size: big, rtl: rtl) }
        case .countdown: break
        case .done: tile.set(.tick, size: big, rtl: rtl)
        case .stopped: tile.set(.square, size: big, rtl: rtl)
        case .failed: tile.set(.bang, size: big, rtl: rtl)
        case .ask: tile.set(.question, size: big, rtl: rtl)
        case .ready: tile.set(.plane, size: big, rtl: rtl)
        }
        lastMain = text; lastSub = under
        if first { stage.measure(); wide = 0 }
        if changed { wide = 0; look(s) }
        relayout(first: first, moved: changed && !first)

        if changed {
            switch s {
            case .done: if !Brand.calm { after(0.1) { [weak self] in self?.burst() } }
            case .failed where !Brand.calm:
                let a = CAKeyframeAnimation(keyPath: "transform.translation.x"); a.values = [0, -11, 9, -6, 4, 0]; a.duration = 0.36; card.add(a, forKey: "shake")
            case .stopped where !Brand.calm:
                let a = CAKeyframeAnimation(keyPath: "transform.translation.y"); a.values = [0, 12, -3, 0]; a.duration = 0.3; card.add(a, forKey: "drop")
            default: break
            }
        }
        hideWork?.cancel()
        if let h = hideAfter {
            let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.hide() } }
            hideWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + h, execute: w)
        }
    }

    /// Light or dark card, frame and bar of a state.
    private func look(_ s: State) {
        let light = s == .done
        card.ease("backgroundColor", to: light ? Brand.paper : Brand.ink, 0.18)
        card.ease("borderColor", to: light ? Brand.line : Brand.rgb(0xFFFFFF, 0.2), 0.18)
        frameLine.ease("opacity", to: Float(s == .countdown || s == .failed ? 1 : 0), 0.15)
        frameLine.lineDashPattern = s == .failed ? [9, 7] : nil
        drain.removeAllAnimations()
        still { drain.opacity = s == .countdown ? 1 : 0 }
    }

    private var textColor: CGColor { state == .done ? Brand.ink : Brand.white }

    private func relayout(first: Bool = false, moved: Bool = false, final: Bool = false) {
        guard let stage else { return }
        let s = state, live = s == .listening
        let ts = tile.size, pad: CGFloat = live ? 18 : 14, gap: CGFloat = 16
        let empty = live && lastMain.isEmpty
        let hint = stay && question.isEmpty ? "Listening" : canType ? "Talk, or type" : question.isEmpty ? "Talk now" : "Your answer…"
        let text = empty ? hint : lastMain
        let long = !live && (text.count > 74)
        let font = Brand.font(live ? (stay ? 21 : 25) : long ? 17 : s == .countdown ? 21 : 18, bold: !long)
        let maxW: CGFloat = live ? 400 : long ? 430 : 330
        let rtl = Brand.rtl(lastMain) ?? Brand.rtl(question) ?? false
        let lines = live ? 3 : long ? 9 : 2
        let plan = Words.plan(text, font, width: maxW, rtl: rtl)

        // The width grows in few steps, so the card does not tremble with each word.
        var textW = maxW
        if live { textW = empty && question.isEmpty ? max(plan.width + 6, stay ? 190 : 0) : max(wide, plan.width <= 236 ? 240 : maxW); if !empty { wide = textW } }
        let color = empty ? Brand.pale : textColor
        let fresh = first || moved || (live && empty != wasEmpty)
        wasEmpty = empty
        main.highlight = live && !empty && !final
        let mh = main.set(text, font, color, width: textW, maxLines: lines, rtl: rtl, newest: live, fresh: fresh, plan: plan).height

        // The question stays above the answer.
        let topText = live ? (waiting.map { "\($0) waits for you" } ?? question) : ""
        var hh: CGFloat = 0
        if !topText.isEmpty {
            hh = head.set(topText, Brand.font(15), Brand.pale, width: textW, maxLines: 4, rtl: Brand.rtl(topText) ?? false, fresh: first).height + 6
        } else if !head.text.isEmpty { head.set("", Brand.font(15), Brand.pale, width: textW, maxLines: 1, rtl: false, fresh: true) }

        // The small line: what you said, or what to press.
        let small = live ? (stay && empty && question.isEmpty ? closeHint : "") : lastSub
        let subFont = Brand.font(14), sh: CGFloat = small.isEmpty ? 0 : Words.lineHeight(subFont)
        let subW = min(textW, small.isEmpty ? 0 : (Words.plan(small.replacingOccurrences(of: "\n", with: " "), subFont, width: 9999, rtl: false).width + 2).rounded(.up))
        still {
            sub.contents = small.isEmpty ? nil : Words.line(small.replacingOccurrences(of: "\n", with: " "), subFont, s == .done ? Brand.soft : Brand.pale, width: subW)
        }
        sub.ease("opacity", to: Float(small.isEmpty ? 0 : 1), 0.12)

        let block = hh + mh + sh + (sh > 0 ? 1 : 0)
        let h = max(ts, block) + pad * 2 + (s == .countdown ? 6 : 0)
        let w = pad + ts + gap + textW + pad + 6
        let textX = rtl ? pad + 6 : pad + ts + gap
        let tileX = rtl ? w - pad - ts : pad
        let y0 = max(pad, (h - (s == .countdown ? 6 : 0) - block) / 2)
        let ty = block > ts + 8 ? pad : (h - (s == .countdown ? 6 : 0) - ts) / 2

        // Place: the middle while you talk, the bottom while it works.
        let u = stage.usable
        var at = live && !stay ? CGPoint(x: u.midX, y: u.midY) : CGPoint(x: u.midX, y: u.maxY - 26 - h / 2)
        if s == .countdown, let k = keepClear { at = HUD.spot(at, CGSize(width: w, height: h), k, in: u) }
        let new = CGSize(width: w.rounded(), height: h.rounded())
        func move(_ l: CALayer, _ key: String, _ p: Any) { if first { still { l.setValue(p, forKeyPath: key) } } else { l.spring(key, to: p, damping: 27, stiffness: 360) } }
        for l in [card, clip] { move(l, "bounds.size", NSValue(size: new)) }
        still { clip.position = .zero }
        if mic.superlayer != nil { move(mic, "position", NSValue(point: CGPoint(x: new.width + 26, y: new.height / 2))) }
        move(tile.layer, "position", NSValue(point: CGPoint(x: tileX, y: ty)))
        still {
            frameLine.frame = CGRect(origin: .zero, size: new)
            frameLine.path = CGPath(roundedRect: CGRect(origin: .zero, size: new).insetBy(dx: 1.5, dy: 1.5), cornerWidth: 11, cornerHeight: 11, transform: nil)
            head.layer.frame = CGRect(x: textX, y: y0, width: textW, height: hh)
            main.layer.frame = CGRect(x: textX - 8, y: y0 + hh, width: textW + 16, height: mh)
            main.layer.bounds.origin.x = -8
            sub.frame = CGRect(x: rtl ? textX + textW - subW : textX, y: y0 + hh + mh + 1, width: subW, height: sh)
            drain.position = CGPoint(x: 0, y: new.height); drain.bounds = CGRect(x: 0, y: 0, width: new.width, height: 7)
        }
        size = new
        if first {
            still { card.position = at; card.transform = CATransform3DIdentity }
            card.ease("opacity", to: Float(1), from: Float(0), 0.12)
            if pop {
                card.spring("transform.scale", to: 1.0, from: 0.7, damping: 19, stiffness: 420)
                card.spring("position", to: NSValue(point: at), from: NSValue(point: CGPoint(x: at.x, y: at.y + 26)), damping: 22, stiffness: 380)
            }
        } else {
            card.removeAnimation(forKey: "transform.scale"); still { card.setValue(1.0, forKeyPath: "transform.scale"); card.opacity = 1 }
            if card.position != at { card.spring("position", to: NSValue(point: at), damping: 26, stiffness: moved ? 230 : 360) }
        }
        for (i, l) in past.enumerated() { l.spring("position", to: NSValue(point: seat(i))) }
    }

    // MARK: countdown

    /// The text that waits for the user's look. The countdown goes to the top when it would cover it.
    var keepClear: CGRect?
    static func spot(_ at: CGPoint, _ size: CGSize, _ text: CGRect, in u: CGRect) -> CGPoint {
        func covers(_ p: CGPoint) -> Bool { CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height).insetBy(dx: -8, dy: -8).intersects(text) }
        let top = CGPoint(x: at.x, y: u.minY + 60 + size.height / 2)
        return covers(at) && !covers(top) ? top : at
    }
    /// `left` seconds of the countdown for this step. The bar drains by itself; the number flips.
    func count(_ what: String, left: Int) {
        Log.write("hud: ▲", detail: "\(what) \(left)")
        guard !headless else { return }
        let again = state == .countdown && visible && lastMain == what
        tile.set(.number(left), size: 76, rtl: Brand.rtl(what) ?? false)
        if !again {
            present(.countdown, what, "Press Esc to stop it")
            still { drain.opacity = 1 }
            drain.ease("transform.scale.x", to: 0.0001, from: 1.0, countdownSeconds, .linear)
        }
        if !Brand.calm {
            let a = CAKeyframeAnimation(keyPath: "transform.scale"); a.values = [1, 1.035, 1]; a.duration = 0.28; card.add(a, forKey: "beat")
        }
    }

    // MARK: the row of past steps

    private func seat(_ i: Int) -> CGPoint { CGPoint(x: card.position.x - size.width / 2 + 17 + CGFloat(i) * 38, y: card.position.y - size.height / 2 - 25) }

    /// The step that just ended jumps out of the tile into the row above the card.
    private func park(_ s: Step) {
        let l = CALayer()
        l.bounds = CGRect(x: 0, y: 0, width: 32, height: 32); l.cornerRadius = 8
        l.backgroundColor = Brand.ink; l.borderWidth = 1; l.borderColor = Brand.rgb(0xFFFFFF, 0.3)
        let g: CALayer
        if let i = s.icon { g = CALayer(); g.contents = Brand.picture(i); g.bounds = CGRect(x: 0, y: 0, width: 26, height: 26) } else { g = Brand.symbol(s.glyph, 13, Brand.white) }
        g.position = CGPoint(x: 16, y: 16)
        l.addSublayer(g)
        still { trail.addSublayer(l) }
        past.append(l)
        if past.count > 9 { let o = past.removeFirst(); o.spring("transform.scale", to: 0.2); o.fadeAway(0.15); for (i, p) in past.enumerated() { p.spring("position", to: NSValue(point: seat(i))) } }
        let to = seat(past.count - 1)
        l.spring("position", to: NSValue(point: to), from: NSValue(point: hangar), damping: 19, stiffness: 320)
        l.spring("transform.scale", to: 1.0, from: 1.5, damping: 19, stiffness: 320)
    }

    private func clearTrail(into: Bool = false) {
        for (i, l) in past.enumerated() {
            let d = into ? Double(i) * 0.02 : 0
            if into { l.ease("position", to: NSValue(point: hangar), 0.22, delay: d, .easeIn); l.ease("transform.scale", to: 0.4, 0.22, delay: d, .easeIn) }
            l.fadeAway(into ? 0.24 : 0.12, delay: d)
        }
        past = []
    }

    /// Small blocks fly out of the tile when the work is done.
    private func burst() {
        guard let stage else { return }
        let c = hangar
        for i in 0..<14 {
            let l = CALayer(), a = Double(i) / 14 * 2 * .pi + 0.2, far = CGFloat(i % 2 == 0 ? 88 : 58), side = CGFloat(i % 3 == 0 ? 12 : 8)
            l.bounds = CGRect(x: 0, y: 0, width: side, height: side); l.cornerRadius = 2.5
            l.backgroundColor = i % 3 == 1 ? Brand.white : Brand.red
            l.borderWidth = 1; l.borderColor = i % 3 == 1 ? Brand.ink : Brand.white
            l.position = c
            still { stage.front.insertSublayer(l, below: card) }
            l.ease("position", to: NSValue(point: CGPoint(x: c.x + cos(a) * far, y: c.y + sin(a) * far * 0.8 - 12)), 0.5)
            l.ease("transform.rotation.z", to: a * 2, 0.5)
            l.ease("transform.scale", to: 0.1, 0.5, .easeIn)
            l.fadeAway(0.5)
        }
    }
}

/// The square at the start of the card. Red with a white sign when all is well, white with a dark sign when it needs you.
@MainActor final class Tile {
    enum Face: Equatable { case empty, plane, bars, dots, orbit, tick, square, bang, question, number(Int), symbol(String), icon(NSImage) }
    let layer = CALayer()
    private let clip = CALayer()
    private var face: Face = .empty
    private var content: CALayer?
    private(set) var size: CGFloat = 52
    private var bars: [CALayer] = []
    private var history = [CGFloat](repeating: 0, count: 5)

    init() {
        layer.backgroundColor = Brand.red; layer.cornerRadius = 10
        clip.masksToBounds = true; clip.cornerRadius = 10
        layer.addSublayer(clip)
        still { fit(52) }
    }
    private func fit(_ s: CGFloat) {
        size = s
        layer.bounds.size = CGSize(width: s, height: s); clip.frame = CGRect(x: 0, y: 0, width: s, height: s)
        content?.position = CGPoint(x: s / 2, y: s / 2)
    }

    func set(_ f: Face, size s: CGFloat, rtl: Bool) {
        if s != size { let old = size; still { fit(s) }; layer.spring("bounds.size", to: NSValue(size: CGSize(width: s, height: s)), from: NSValue(size: CGSize(width: old, height: old))) }
        guard f != face else { return }
        let was = face
        face = f
        let white: Bool, dark: Bool
        switch f { case .square, .bang, .question, .number: white = true; default: white = false }
        if case .icon = f { dark = true } else { dark = false }
        layer.ease("backgroundColor", to: dark ? Brand.rgb(0xFFFFFF, 0.12) : white ? Brand.white : Brand.red, 0.14)
        let c = make(f, s)
        c.position = CGPoint(x: s / 2, y: s / 2)
        still { clip.addSublayer(c) }
        // The old sign leaves upwards, the new one comes from below: a flip.
        if let o = content, was != .empty {
            o.ease("position.y", to: -s * 0.5, 0.16, .easeIn); o.fadeAway(0.16)
            if !Brand.calm { c.spring("position.y", to: s / 2, from: s * 1.5, damping: 22, stiffness: 480) }
            c.ease("opacity", to: Float(1), from: Float(0), 0.12)
        } else { content?.removeFromSuperlayer() }
        content = c
    }

    private func stroke(_ p: CGPath, _ color: CGColor, _ w: CGFloat, _ s: CGFloat, delay: Double = 0.06) -> CAShapeLayer {
        let l = CAShapeLayer(); l.frame = CGRect(x: 0, y: 0, width: s, height: s)
        l.path = p; l.fillColor = nil; l.strokeColor = color; l.lineWidth = w; l.lineCap = .round; l.lineJoin = .round
        l.ease("strokeEnd", to: 1.0, from: 0.0, 0.3, delay: delay)
        return l
    }

    private func make(_ f: Face, _ s: CGFloat) -> CALayer {
        let box = CALayer(); box.bounds = CGRect(x: 0, y: 0, width: s, height: s)
        let mid = CGPoint(x: s / 2, y: s / 2)
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
        bars = []
        switch f {
        case .empty: break
        case .plane:
            let p = Brand.planeLayer(s * 0.6, Brand.white); p.position = mid; box.addSublayer(p)
            if !Brand.calm { p.loop("transform.translation.y", [0, -3, 0], 1.6) }
        case .bars, .dots:
            for i in 0..<5 {
                let b = CALayer(); b.backgroundColor = Brand.white; b.cornerRadius = 3
                b.bounds = CGRect(x: 0, y: 0, width: 6, height: 6); b.position = CGPoint(x: s / 2 + CGFloat(i - 2) * 10, y: s / 2)
                box.addSublayer(b); if f == .bars { bars.append(b) } else {
                    b.loop("transform.translation.y", [0, -7, 0, 0], 0.7, times: [0, 0.2, 0.4, 1])
                    b.timeOffset = 0.7 - Double(i) * 0.08
                }
            }
        case .orbit:
            // A plane that flies circles, with its trail behind it.
            let spin = CALayer(); spin.bounds = box.bounds; spin.position = mid
            let r = s * 0.29
            let g = CAGradientLayer(); g.type = .conic; g.frame = spin.bounds
            g.startPoint = CGPoint(x: 0.5, y: 0.5); g.endPoint = CGPoint(x: 0.5, y: 0)
            g.colors = [Brand.rgb(0xFFFFFF, 0), Brand.rgb(0xFFFFFF, 0), Brand.white]; g.locations = [0, 0.35, 0.95]
            let m = CAShapeLayer(); m.path = CGPath(ellipseIn: CGRect(x: s / 2 - r, y: s / 2 - r, width: r * 2, height: r * 2), transform: nil)
            m.fillColor = nil; m.strokeColor = Brand.white; m.lineWidth = 3.5
            g.mask = m; spin.addSublayer(g)
            let p = Brand.planeLayer(s * 0.42, Brand.white); p.position = CGPoint(x: s / 2, y: s / 2 - r)
            p.setAffineTransform(CGAffineTransform(rotationAngle: .pi * 0.27))
            spin.addSublayer(p)
            box.addSublayer(spin)
            let a = CABasicAnimation(keyPath: "transform.rotation.z"); a.fromValue = 0; a.toValue = 2 * Double.pi; a.duration = 1.05; a.repeatCount = .infinity
            spin.add(a, forKey: "spin")
        case .tick:
            let p = CGMutablePath(); p.move(to: pt(0.26, 0.53)); p.addLine(to: pt(0.43, 0.70)); p.addLine(to: pt(0.75, 0.33))
            box.addSublayer(stroke(p, Brand.white, s * 0.1, s))
        case .square:
            let q = CALayer(); q.backgroundColor = Brand.ink; q.cornerRadius = 4; q.bounds = CGRect(x: 0, y: 0, width: s * 0.4, height: s * 0.4); q.position = mid; box.addSublayer(q)
        case .bang:
            let p = CGMutablePath(); p.move(to: pt(0.5, 0.24)); p.addLine(to: pt(0.5, 0.56)); p.move(to: pt(0.5, 0.76)); p.addLine(to: pt(0.5, 0.761))
            box.addSublayer(stroke(p, Brand.ink, s * 0.12, s))
        case .question:
            let p = CGMutablePath(); p.move(to: pt(0.34, 0.37)); p.addCurve(to: pt(0.5, 0.58), control1: pt(0.36, 0.12), control2: pt(0.84, 0.28))
            p.move(to: pt(0.5, 0.77)); p.addLine(to: pt(0.5, 0.771))
            box.addSublayer(stroke(p, Brand.ink, s * 0.11, s))
            if !Brand.calm { box.loop("transform.rotation.z", [0, -0.12, 0.12, 0, 0], 1.8, times: [0, 0.1, 0.25, 0.35, 1]) }
        case .number(let n):
            let t = CATextLayer(); t.contentsScale = Brand.scale; t.alignmentMode = .center
            t.string = NSAttributedString(string: "\(n)", attributes: [.font: Brand.font(s * 0.62, bold: true), .foregroundColor: NSColor(cgColor: Brand.ink)!])
            t.bounds = CGRect(x: 0, y: 0, width: s, height: s * 0.94); t.position = CGPoint(x: s / 2, y: s * 0.49); box.addSublayer(t)
        case .symbol(let n):
            let g = Brand.symbol(n, s * 0.42, Brand.white); g.position = mid; box.addSublayer(g)
        case .icon(let i):
            let g = CALayer(); g.contents = Brand.picture(i)
            g.contentsGravity = .resizeAspect; g.bounds = CGRect(x: 0, y: 0, width: s * 0.94, height: s * 0.94); g.position = mid; box.addSublayer(g)
        }
        return box
    }

    /// The bars follow the voice. In silence they are five dots.
    func level(_ v: CGFloat) {
        guard bars.count == 5 else { return }
        history.removeFirst(); history.append(max(0, v - 0.18) / 0.82)
        let order = [0, 2, 4, 3, 1]              // the newest sound is in the middle
        CATransaction.begin(); CATransaction.setAnimationDuration(0.09)
        for (i, b) in bars.enumerated() { b.bounds.size.height = 6 + history[order[i]] * (size * 0.66 - 6) }
        CATransaction.commit()
    }
}
