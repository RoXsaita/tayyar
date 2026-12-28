import AppKit
import AVFoundation
import Metal
import QuartzCore

/// Draws every state and action of the interface into a video, on a drawn desktop, without touching the screen.
/// It runs the same code as the app (HUD, Magic), so the film shows what the app shows.
/// Tayyar --film OUT.mov [--stills DIR] [--only listen]
@MainActor enum Film {
    static let size = CGSize(width: 1728, height: 1080)
    static let k: CGFloat = 1.25

    static func make(_ out: String, stills: String?, only: String?) async {
        let stage = Stage(film: size)
        let hud = HUD(stage: stage), magic = Magic(stage: stage, hud: hud)
        let desk = Desk(); stage.root.insertSublayer(desk.layer, at: 0)
        let holder = CALayer(); holder.frame = CGRect(x: 0, y: 0, width: size.width * k, height: size.height * k)
        holder.addSublayer(stage.root)
        holder.sublayerTransform = CATransform3DConcat(CATransform3DMakeScale(1, -1, 1), CATransform3DIdentity)      // Metal draws from the bottom
        stage.root.anchorPoint = .zero; stage.root.position = .zero
        stage.root.setAffineTransform(CGAffineTransform(scaleX: k, y: k))
        guard let cam = Camera(holder, URL(fileURLWithPath: out), stills: stills) else { print("no camera"); return }
        cam.start()
        await Scenes(hud: hud, magic: magic, desk: desk, cam: cam).play(only)
        await cam.stop()
        // What each call costs the app's own thread. The pictures themselves are drawn by the window server.
        func cost(_ n: String, _ f: (Int) -> Void) {
            var t: [Double] = []
            for i in 0..<60 { let a = CACurrentMediaTime(); f(i); CATransaction.flush(); t.append(CACurrentMediaTime() - a) }
            print(String(format: "%@: %.2f ms, slowest %.2f ms", n, t.sorted()[30] * 1000, t.max()! * 1000))
        }
        let long = "Open the shop page and fill in my name and the city then scroll down and tell me what it says about late orders and returns".split(separator: " ")
        cost("live words") { hud.listen(long.prefix($0 % long.count + 1).joined(separator: " ")) }
        hud.show("◆ Thinking", "x")
        cost("a step on the card") { hud.act(Step(glyph: $0 % 2 == 0 ? "globe" : "keyboard.fill", verb: "Click", object: "Save \($0)"), heard: "x") }
        cost("flight and press") { magic.ripple(at: CGPoint(x: 100 + $0 * 9, y: 300), delay: magic.glide(to: CGPoint(x: 100 + $0 * 9, y: 300))) }
        cost("held keys") { magic.held($0 % 2 == 0 ? [("↑", nil)] : [("↑", nil), ("←", Date().addingTimeInterval(0.4))]) }
        cost("typing ribbon") { magic.type("Dana Weiss \($0)") }
        cost("app icon") { _ in magic.launch(NSWorkspace.shared.icon(forFile: "/System/Applications/Notes.app")) }
        print(String(format: "%d frames, %.1f ms a frame in the middle, %.1f ms for the slowest 1%%", cam.times.count, cam.times.sorted()[cam.times.count / 2] * 1000, cam.times.sorted()[cam.times.count * 99 / 100] * 1000))
    }

    /// A drawn desktop: a web shop form on the left, a dark window on the right. No real app and no real data.
    @MainActor final class Desk {
        let layer = CALayer()
        let web = CGRect(x: 90, y: 90, width: 980, height: 820), dark = CGRect(x: 1110, y: 150, width: 530, height: 620)
        let webLayer = CALayer(), darkLayer = CALayer(), page = CALayer()
        let name = CGRect(x: 180, y: 380, width: 520, height: 46), city = CGRect(x: 180, y: 480, width: 520, height: 46), save = CGRect(x: 180, y: 600, width: 170, height: 50), send = CGRect(x: 370, y: 600, width: 170, height: 50)
        var fields: [CATextLayer] = []

        init() {
            layer.frame = CGRect(origin: .zero, size: Film.size)
            let g = CAGradientLayer(); g.frame = layer.frame; g.colors = [Brand.rgb(0x8FA3AD), Brand.rgb(0x55656E)]; layer.addSublayer(g)
            let bar = box(CGRect(x: 0, y: 0, width: Film.size.width, height: 28), Brand.rgb(0xFFFFFF, 0.55), 0); layer.addSublayer(bar)
            window(webLayer, web, Brand.rgb(0xFFFFFF), Brand.rgb(0xE6E7E9)); window(darkLayer, dark, Brand.rgb(0x1E2329), Brand.rgb(0x2B3138))
            func on(_ r: CGRect, _ w: CGRect) -> CGRect { r.offsetBy(dx: -w.minX, dy: -w.minY) }
            page.frame = CGRect(x: 0, y: 44, width: web.width, height: web.height - 44); page.masksToBounds = true
            let inner = CALayer(); inner.frame = CGRect(x: 0, y: -44, width: web.width, height: web.height + 500); page.addSublayer(inner); webLayer.addSublayer(page)
            inner.addSublayer(text("Order form", CGRect(x: 90, y: 110, width: 500, height: 50), 34, 0x20242A))
            inner.addSublayer(text("Name", on(CGRect(x: 180, y: 352, width: 300, height: 26), web), 16, 0x5A616B))
            inner.addSublayer(text("City", on(CGRect(x: 180, y: 452, width: 300, height: 26), web), 16, 0x5A616B))
            for i in 0..<3 { inner.addSublayer(box(CGRect(x: 90, y: 180 + CGFloat(i) * 22, width: [560, 610, 420][i], height: 10), Brand.rgb(0xD5D8DC), 5)) }
            for r in [name, city] {
                let f = box(on(r, web), Brand.rgb(0xF6F7F8), 6); f.borderWidth = 1; f.borderColor = Brand.rgb(0xB9BEC5); inner.addSublayer(f)
                let t = text("", CGRect(x: 14, y: 11, width: 480, height: 28), 18, 0x20242A); f.addSublayer(t); fields.append(t)
            }
            for (r, n, c) in [(save, "Save", 0x2F6FDE), (send, "Send", 0x2F6FDE)] { let b = box(on(r, web), Brand.rgb(c), 8); let t = text(n, CGRect(x: 0, y: 12, width: 170, height: 28), 18, 0xFFFFFF); t.alignmentMode = .center; b.addSublayer(t); inner.addSublayer(b) }
            for i in 0..<8 { inner.addSublayer(box(CGRect(x: 90, y: 640 + CGFloat(i) * 34, width: i % 3 == 2 ? 500 : 760, height: 12), Brand.rgb(0xD5D8DC), 6)) }
            for i in 0..<12 { darkLayer.addSublayer(box(CGRect(x: 30, y: 80 + CGFloat(i) * 38, width: [330, 250, 410, 190][i % 4], height: 12), Brand.rgb(0x5C6773), 6)) }
        }
        func box(_ r: CGRect, _ c: CGColor, _ radius: CGFloat) -> CALayer { let l = CALayer(); l.frame = r; l.backgroundColor = c; l.cornerRadius = radius; return l }
        func text(_ s: String, _ r: CGRect, _ size: CGFloat, _ c: Int) -> CATextLayer { let t = CATextLayer(); t.contentsScale = 2; t.font = NSFont.systemFont(ofSize: size, weight: .medium); t.fontSize = size; t.string = s; t.foregroundColor = Brand.rgb(c); t.frame = r; return t }
        func window(_ l: CALayer, _ r: CGRect, _ bg: CGColor, _ head: CGColor) {
            l.frame = r; l.backgroundColor = bg; l.cornerRadius = 12; l.shadowColor = Brand.rgb(0); l.shadowOpacity = 0.35; l.shadowRadius = 24; l.shadowOffset = CGSize(width: 0, height: 12)
            let h = box(CGRect(x: 0, y: 0, width: r.width, height: 44), head, 12); h.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]; l.addSublayer(h)
            h.name = "head"; for i in 0..<3 { h.addSublayer(box(CGRect(x: 18 + CGFloat(i) * 22, y: 15, width: 13, height: 13), Brand.rgb(0x9AA1AA), 6.5)) }
            layer.addSublayer(l)
        }
    }

    /// The scenes. Each one uses the calls the app itself uses, at the speed the app has.
    @MainActor struct Scenes {
        let hud: HUD, magic: Magic, desk: Desk, cam: Camera

        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        func shot(_ n: String) { cam.still = n }
        func speak(_ s: String, pace: Double = 0.2, at: Int = 0, name: String = "") async {
            hud.listen(""); var words: [Substring] = []
            await wait(0.5)
            for (i, w) in s.split(separator: " ").enumerated() {
                words.append(w); hud.listen(words.joined(separator: " "))
                if i + 1 == at { await wait(0.12); shot(name) }
                for _ in 0..<Int(pace / 0.04) { hud.level(Float.random(in: 0.35...0.95)); await wait(0.04) }
            }
            hud.endListening(); await wait(0.12)
        }

        func play(_ only: String?) async {
            let icon = { (n: String) -> NSImage in NSWorkspace.shared.icon(forFile: "/System/Applications/\(n).app") }
            func want(_ n: String) -> Bool { only == nil || only!.split(separator: ",").contains(Substring(n)) }
            await wait(0.4)
            if want("ready") {
                hud.show("✈︎ Tayyar is ready", "Hold right ⌘ and talk"); await wait(0.6); shot("ready"); await wait(1); hud.hide(); await wait(0.5)
            }
            if want("titles") {
                let t = "Solve this puzzle for me"
                await speak(t); hud.show("◆ Thinking", t); magic.working(true); await wait(0.9); shot("title-0")
                hud.think("Reading the grid", t); await wait(0.08); shot("title-1"); await wait(0.5); shot("title-2")
                hud.think("Working out the empty cells in the lower…", t); hud.think("Checking the middle row", t); await wait(0.9); shot("title-3"); await wait(0.6)
                hud.act(Step(glyph: "cursorarrow.rays", verb: "Click", object: "Row 1"), heard: t); await wait(0.5); shot("title-4"); await wait(0.5)
                hud.think(nil, t); await wait(0.4); shot("title-5"); await wait(0.5)
                magic.working(false); hud.show("✓ The puzzle is solved.", t); hud.think("Reading the grid", t); await wait(0.5); shot("title-6"); await wait(0.6); hud.hide(); await wait(0.4)
            }
            if want("form") {
                let t = "Fill in my name and the city Amman then save it"
                await speak(t, at: 8, name: "listen-en")
                hud.show("◆ Thinking", t); magic.working(true); await wait(0.45); shot("thinking"); await wait(0.45)
                for (i, (r, label, v)) in [(desk.name, "Name", "Dana Weiss"), (desk.city, "City", "Amman")].enumerated() {
                    hud.act(Step(glyph: "character.cursor.ibeam", verb: "Fill in", object: label, detail: v), heard: t)
                    magic.target = r
                    let d = magic.glide(to: CGPoint(x: r.midX, y: r.midY)); magic.ripple(at: CGPoint(x: r.midX, y: r.midY), delay: d)
                    await wait(0.2); shot("click-\(i)"); await wait(0.12)
                    magic.type(v); desk.fields[i].string = v; await wait(0.3); shot("type-\(i)"); await wait(0.45)
                }
                hud.act(Step(glyph: "cursorarrow.rays", verb: "Click", object: "Save"), heard: t)
                magic.target = desk.save
                let c = CGPoint(x: desk.save.midX, y: desk.save.midY); let d = magic.glide(to: c); magic.ripple(at: c, delay: d)
                await wait(d + 0.1); shot("click-save"); await wait(0.6)
                magic.working(false); hud.show("✓ The form is saved.", t); await wait(0.35); shot("done"); await wait(1.5); hud.hide(); await wait(0.5)
            }
            if want("arabic") {
                let t = "افتح المفكرة واكتبلي قائمة أغراض الرحلة لعمّان وبعدين رتبها على يمين الشاشة جنب Chrome"
                await speak(t, pace: 0.24, at: 12, name: "listen-ar")
                hud.show("◆ Thinking", t); magic.working(true); await wait(0.5)
                hud.act(Step(glyph: "app.fill", verb: "Open", object: "Notes", icon: icon("Notes")), heard: t)
                magic.launch(icon("Notes")); await wait(0.42); shot("open-app")
                let n = CGRect(x: 520, y: 200, width: 760, height: 560)
                let w = CALayer(); desk.window(w, n, Brand.rgb(0xFFFFFF), Brand.rgb(0xF0EDE4)); w.ease("opacity", to: Float(1), from: Float(0), 0.2)
                magic.landed(n); await wait(0.12); shot("open-app-2"); await wait(0.5)
                hud.act(Step(glyph: "keyboard.fill", verb: "Type", detail: "ملابس، شاحن، جواز السفر"), heard: t)
                let line = desk.text("ملابس، شاحن، جواز السفر", CGRect(x: 40, y: 80, width: 680, height: 40), 24, 0x20242A); line.alignmentMode = .right; w.addSublayer(line)
                magic.type("ملابس، شاحن، جواز السفر"); await wait(0.45); shot("type-ar"); await wait(0.5)
                hud.act(Step(glyph: "macwindow", verb: "Notes to the right half", icon: icon("Notes")), heard: t)
                let to = CGRect(x: 864, y: 28, width: 864, height: 1052)
                magic.outline(n, to); w.spring("position", to: NSValue(point: CGPoint(x: to.midX, y: to.midY)), damping: 30); w.spring("bounds.size", to: NSValue(size: to.size), damping: 30); w.sublayers?.first { $0.name == "head" }?.spring("bounds.size", to: NSValue(size: CGSize(width: to.width, height: 44)), damping: 30); w.sublayers?.first { $0.name == "head" }?.spring("position.x", to: to.width / 2, damping: 30); line.spring("position.x", to: to.width - 380, damping: 30)
                await wait(0.2); shot("window"); await wait(0.7)
                magic.working(false); hud.show("✓ القائمة جاهزة على يمين الشاشة.", t); await wait(0.4); shot("done-ar"); await wait(1.4); hud.hide(); w.fadeAway(0.3); await wait(0.5)
            }
            if want("type") {
                let box = TypeBox(), t = "Put the shop on the left and Notes on the right"
                hud.canType = true; hud.listen(""); await wait(0.7); shot("tap"); hud.canType = false; hud.hide()
                let l = CALayer(); l.shadowColor = Brand.rgb(0); l.shadowOpacity = 0.4; l.shadowRadius = 26; l.shadowOffset = CGSize(width: 0, height: 12); l.contentsScale = 2
                magic.stage.front.addSublayer(l)
                var top: CGFloat = 0
                for i in 1...t.count {
                    if let (img, s) = box.picture(String(t.prefix(i)), app: icon("Notes"), name: "Notes") {
                        still { l.contents = img; l.bounds = CGRect(origin: .zero, size: s); if i == 1 { top = Film.size.height / 2 - s.height / 2 }; l.position = CGPoint(x: Film.size.width / 2, y: top + s.height / 2) }
                    }
                    if i == 1 { l.spring("transform.scale", to: 1.0, from: 0.8, damping: 20, stiffness: 420) }
                    if i == t.count - 6 { shot("typing") }
                    await wait(0.028)
                }
                await wait(0.5); l.removeFromSuperlayer(); hud.take(t); await wait(0.05)
                hud.show("◆ Thinking", t); magic.working(true); await wait(0.5)
                let half = CGRect(x: 0, y: 28, width: 864, height: 1052)
                hud.act(Step(glyph: "macwindow", verb: "Shop to the left half"), heard: t); magic.outline(desk.web, half); await wait(0.25); shot("window-2"); await wait(0.6)
                magic.working(false); hud.show("✓ Both are side by side.", t); await wait(1.2); hud.hide(); await wait(0.5)
            }
            if want("page") {
                let t = "What does the return page say about late orders"
                await speak(t, pace: 0.16)
                hud.show("◆ Thinking", t); magic.working(true); await wait(0.4)
                hud.act(Step(glyph: "globe", verb: "Open", object: "shop.example.com"), heard: t); magic.page("shop.example.com", in: desk.web); await wait(0.5); shot("page"); await wait(0.5); magic.pageDone()
                hud.act(Step(glyph: "chevron.down.2", verb: "Scroll", object: "down"), heard: t); magic.scroll("down", in: desk.web); await wait(0.35); shot("scroll"); await wait(0.5)
                hud.act(Step(glyph: "text.viewfinder", verb: "Read", object: "the page"), heard: t); magic.scan(desk.web); await wait(0.3); shot("read"); await wait(0.5)
                hud.act(Step(glyph: "command", verb: "Press", object: "⌘ ⇧ T"), heard: t); magic.keys(["⌘⇧T", "↓", "↩"]); await wait(0.35); shot("keys"); await wait(0.7)
                magic.working(false)
                hud.show("✓ You can send a late order back in 30 days. The shop pays for the return if the parcel came more than five days late, and you get the money back on the same card in about a week.", t); await wait(0.5); shot("answer"); await wait(2.4); hud.hide(); await wait(0.5)
            }
            if want("hold") {
                let t = "Drive the car"
                await speak(t)
                hud.show("◆ Thinking", t); magic.working(true); await wait(0.4)
                hud.act(Step(glyph: "gamecontroller.fill", verb: "Hold", object: "↑"), heard: t); magic.held([("↑", nil)]); await wait(0.6); shot("hold-1"); await wait(0.4)
                magic.held([("↑", nil), ("←", Date().addingTimeInterval(1))]); await wait(0.5); shot("hold-2"); await wait(0.5)
                magic.held([("↑", nil)]); await wait(0.08); shot("hold-3"); await wait(0.4)
                magic.held([("↑", nil), ("SPACE", nil), ("⇧", nil)]); await wait(0.5); shot("hold-4"); await wait(0.3); magic.held([]); await wait(0.5)
                magic.working(false); hud.show("✓ The round is over.", t); await wait(0.8); hud.hide(); await wait(0.4)
            }
            if want("send") {
                let t = "Send it"
                await speak(t)
                hud.show("◆ Thinking", t); magic.working(true); await wait(0.4)
                for i in [3, 2, 1] { hud.count("Send the message", left: i); await wait(0.5); if i == 2 { shot("countdown") }; await wait(0.5) }
                hud.act(Step(glyph: "cursorarrow.rays", verb: "Click", object: "Send"), heard: t); magic.target = desk.send
                let c = CGPoint(x: desk.send.midX, y: desk.send.midY); magic.ripple(at: c, delay: magic.glide(to: c)); await wait(0.7)
                magic.working(false); hud.show("✓ Sent.", t); await wait(1.2); hud.hide(); await wait(0.4)
            }
            if want("pill") {
                hud.closeHint = "Tap right ⌘ to close"; hud.stay = true; hud.hide(); hud.micOpen = true; await wait(0.7); shot("pill-1-open"); await wait(0.3)
                let t = "Open Notes and write a shopping list"
                hud.listen("Open Notes and"); for _ in 0..<8 { hud.level(Float.random(in: 0.4...0.95)); await wait(0.04) }; shot("pill-2-words"); await wait(0.2); hud.listen(t); await wait(0.4)
                hud.show("◆ Thinking", t); magic.working(true); await wait(0.4)
                hud.act(Step(glyph: "app.fill", verb: "Open", object: "Notes", icon: icon("Notes")), heard: t); await wait(0.6)
                hud.aside("now make the title bigger"); await wait(0.3); shot("pill-3-while-it-works"); await wait(0.3)
                hud.show("◆ Next: now make the title bigger", t); await wait(0.4); shot("pill-4-next"); await wait(0.4)
                hud.show("? Send the message?", "Tap right ⌘ or say yes. Esc stops it."); await wait(0.6); shot("pill-5-question"); await wait(0.4)
                magic.working(false); hud.show("✓ The list is in a new note.", t, hideAfter: 1); await wait(0.6); shot("pill-6-done"); await wait(1.2); shot("pill-7-open-again"); await wait(0.3)
                hud.micOpen = false; hud.stay = false; hud.hide(); await wait(0.5); shot("pill-8-closed"); await wait(0.3)
            }
            if want("ask") {
                hud.show("? Which Dana do you mean, Dana Weiss or Dana Khoury?", "Write to Dana"); await wait(0.6); shot("ask"); await wait(0.8)
                hud.listen(""); await wait(0.5); shot("ask-listen")
                for i in 1...2 { hud.listen(["Dana", "Dana Khoury"][i - 1]); await wait(0.35) }; shot("ask-answer"); await wait(0.4)
                hud.endListening(); hud.hide(); await wait(0.5)
            }
            if want("stop") {
                hud.show("◆ Thinking", "Close all the tabs"); await wait(0.6); hud.show("■ Stopped", ""); await wait(0.4); shot("stopped"); await wait(0.8)
                hud.hide(); await wait(0.4)
                hud.show("✕ The button “Pay” is grey now.", "Pay the bill"); await wait(0.5); shot("failed"); await wait(1.2); hud.hide(); await wait(0.5)
            }
        }
    }

    /// Records a layer tree with its animations at 60 frames a second.
    @MainActor final class Camera {
        let writer: AVAssetWriter, input: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor
        let device: MTLDevice, queue: MTLCommandQueue, renderer: CARenderer, texture: MTLTexture
        let w: Int, h: Int, stills: URL?
        var timer: Timer?, n = 0, times: [Double] = [], still: String?, t0 = 0.0

        init?(_ l: CALayer, _ url: URL, stills dir: String?) {
            w = Int(l.bounds.width) / 2 * 2; h = Int(l.bounds.height) / 2 * 2
            try? FileManager.default.removeItem(at: url)
            guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue(), let wr = try? AVAssetWriter(url: url, fileType: .mov) else { return nil }
            device = d; queue = q; writer = wr
            input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h, AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 14_000_000]])
            input.expectsMediaDataInRealTime = true
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
            writer.add(input); writer.startWriting(); writer.startSession(atSourceTime: .zero)
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
            td.usage = [.renderTarget, .shaderRead]; td.storageMode = .shared
            texture = d.makeTexture(descriptor: td)!
            renderer = CARenderer(mtlTexture: texture, options: [kCARendererColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, kCARendererMetalCommandQueue: q])
            renderer.layer = l; renderer.bounds = l.bounds
            stills = dir.map { URL(fileURLWithPath: $0) }
            if let s = stills { try? FileManager.default.createDirectory(at: s, withIntermediateDirectories: true) }
        }
        func start() {
            t0 = CACurrentMediaTime()
            timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.frame() } }
            RunLoop.main.add(timer!, forMode: .common)
        }
        func frame() {
            let now = CACurrentMediaTime()
            let at = Int((now - t0) * 60)
            guard at > n || n == 0, input.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool else { return }
            n = at
            CATransaction.flush()
            renderer.beginFrame(atTime: now, timeStamp: nil)
            renderer.addUpdate(renderer.bounds)
            renderer.render(); renderer.endFrame()
            if let cb = queue.makeCommandBuffer() { cb.commit(); cb.waitUntilCompleted() }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let pb else { return }
            CVPixelBufferLockBaseAddress(pb, [])
            texture.getBytes(CVPixelBufferGetBaseAddress(pb)!, bytesPerRow: CVPixelBufferGetBytesPerRow(pb), from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            if let s = still, let dir = stills {
                still = nil
                if let c = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), let i = c.makeImage() {
                    try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(s + ".png"))
                }
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(at), timescale: 60))
            times.append(CACurrentMediaTime() - now)
        }
        func stop() async { timer?.invalidate(); input.markAsFinished(); await writer.finishWriting() }
    }
}
