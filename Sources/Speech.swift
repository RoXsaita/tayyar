import AppKit
import AVFoundation
import CoreAudio
import Speech

/// Live speech to text on this Mac (nothing goes to a server), with Apple's DictationTranscriber.
/// Measured 22 Dec 2026: words are final about 0.05 s after the sound ends.
final class Listener {
    let locale: Locale
    private var micWanted = false               // true only from the key press until the key is up: nothing else may open the microphone
    var onLevel: ((Float) -> Void)?
    var onText: ((String, Bool) -> Void)?       // (text, isFinal), always on the main thread
    var words: [String] = []                    // names that help the recogniser: apps, people, labels on the screen
    private(set) var lastText = ""
    private(set) var finished = true

    final class Session {
        let transcriber: DictationTranscriber
        let analyzer: SpeechAnalyzer
        var format: AVAudioFormat?
        var input: AsyncStream<AnalyzerInput>.Continuation?
        var reader: Task<Void, Never>?
        init(_ locale: Locale) {
            transcriber = DictationTranscriber(locale: locale, contentHints: [.shortForm], transcriptionOptions: [],
                                               reportingOptions: [.volatileResults, .frequentFinalization], attributeOptions: [.transcriptionConfidence])
            analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        }
    }
    private var ready: Session?                 // prepared ahead, so the first word is not lost
    private var live: Session?
    // The second listener. It works only while the first one is not sure of its words, as with Arabic.
    var second = false                          // the setting
    var file: URL?                              // tests: this sound, at real speed, in place of the microphone
    private var sound = Sound()
    private var sure: [(Double, Double)] = []   // confidence and length of each word of the first listener
    private(set) var arabic = false             // what he says is Arabic, or both: the words come from the second listener
    private(set) var first = ""                 // what the first listener wrote
    private var writing: (upTo: Int, task: Task<Bool, Never>)?      // the pass that runs now
    private var covered = 0, asked = 0, lastWords = "", closing = false
    private var round = 0
    private(set) var problem: String?

    init(locale: String) { self.locale = Locale(identifier: locale) }

    /// Loads the model and prepares the next session. Call at launch and after each use.
    func prepare() {
        Task { @MainActor in
            do {
                let s = Session(locale)
                let status = await AssetInventory.status(forModules: [s.transcriber])
                if status == .unsupported { problem = "Speech in this language is not available on this Mac."; return }
                if status != .installed, let r = try await AssetInventory.assetInstallationRequest(supporting: [s.transcriber]) {
                    problem = "The speech model for this language is downloading."
                    try await r.downloadAndInstall()
                }
                s.format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [s.transcriber])
                try await s.analyzer.prepareToAnalyze(in: s.format)
                ready = s; problem = nil
            } catch { problem = "Speech: \(error.localizedDescription)"; Log.write("speech prepare failed: \(error)") }
        }
    }

    @MainActor func start() throws {
        cancel()
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw Mic.Why.notAllowed }
        guard let s = ready, let fmt = s.format else { prepare(); throw ToolFail(problem ?? "Still starting. Try again in a second.") }
        ready = nil; live = s; lastText = ""; finished = false
        sound = Sound(); sure = []; arabic = false; first = ""; covered = 0; asked = 0; lastWords = ""; closing = false
        round += 1
        let me = round
        let (seq, cont) = AsyncStream<AnalyzerInput>.makeStream()
        s.input = cont
        micWanted = true
        do { try openMic(cont, fmt) } catch { stopMic(); live = nil; finished = true; cont.finish(); prepare(); throw error }
        read(s, me)
        if second, fmt.sampleRate == 16000 { listenTwice(me) }
        let hints = Array(words.prefix(150))
        Task {
            let c = AnalysisContext(); c.contextualStrings[.general] = hints
            try? await s.analyzer.setContext(c)
            do { try await s.analyzer.start(inputSequence: seq) } catch { Log.write("speech start failed: \(error)") }
        }
    }

    /// Connects the microphone that the Mac uses now. The sound devices can be changing just then, so it gets three tries.
    @MainActor private func openMic(_ cont: AsyncStream<AnalyzerInput>.Continuation, _ fmt: AVAudioFormat) throws {
        if let file { play(file, cont, fmt); return }
        var why: Error = Mic.Why.none
        for n in 0..<3 {
            if n > 0 { Thread.sleep(forTimeInterval: 0.06) }
            do { try connect(cont, fmt); if n > 0 { Log.write("microphone: open at try \(n + 1)") }; return } catch { why = error }
            if why as? Mic.Why == .notAllowed { break }
        }
        throw why
    }

    @MainActor private func connect(_ cont: AsyncStream<AnalyzerInput>.Continuation, _ fmt: AVAudioFormat) throws {
        let sound = sound
        var conv: AVAudioConverter?, lastLevel = Date.distantPast       // used on the thread of the microphone only
        try Mic.shared.open(sound: { [weak self] buf in
            if conv == nil { conv = AVAudioConverter(from: buf.format, to: fmt) }
            if let o = Listener.convert(buf, conv, fmt) { Listener.keep(o, sound); cont.yield(AnalyzerInput(buffer: o)) }
            guard Date().timeIntervalSince(lastLevel) > 0.04, let ch = buf.floatChannelData?[0], buf.frameLength > 0 else { return }
            lastLevel = Date()
            var sum: Float = 0
            for i in 0..<Int(buf.frameLength) { sum += ch[i] * ch[i] }
            let v = min(1, max(0, (20 * log10(max(sqrt(sum / Float(buf.frameLength)), 1e-5)) + 50) / 40))     // -50 dB..-10 dB -> 0..1
            DispatchQueue.main.async { self?.onLevel?(v) }
        }, changed: { [weak self] in MainActor.assumeIsolated { self?.reconnect() } })
        Mic.shared.owner = self
    }

    /// The microphone changed while he talks, for example because a headset connected: the new one takes over in the same sentence.
    @MainActor private func reconnect(_ n: Int = 0) {
        guard micWanted, let s = live, !finished, let cont = s.input, let fmt = s.format else { return }
        let me = round
        do { try connect(cont, fmt); Log.write("microphone changed while listening") } catch {
            guard n < 3 else { Log.write("microphone: no new one"); stop(); return }
            after(0.25) { [weak self] in guard let self, self.round == me else { return }; self.reconnect(n + 1) }
        }
    }

    private func read(_ s: Session, _ me: Int) {
        s.reader = Task { @MainActor [weak self] in
            var fixed = ""
            do {
                for try await r in s.transcriber.results {
                    guard let self, self.round == me, !self.finished else { return }
                    let t = String(r.text.characters)
                    if r.isFinal {
                        fixed += t; self.first = Listener.tidy(fixed)
                        for q in r.text.runs { if let c = q.transcriptionConfidence { self.sure.append((c, Double(r.text[q.range].characters.count))) } }
                    } else { self.first = Listener.tidy(fixed + t) }
                    guard !self.arabic, !self.closing else { continue }
                    self.lastText = self.first
                    // Words that it is not sure of are mostly Arabic, written as English. They are not shown.
                    self.onText?(self.unsure ? "…" : self.lastText, false)
                }
            } catch { Log.write("speech ended: \(error)") }
            guard let self, self.round == me else { return }
            self.end()
        }
    }

    // MARK: two listeners

    /// How sure the first listener is of its words. On his voice, 23 Dec 2026: 0.04 to 0.38 for Arabic, 0.46 to 0.97 for English.
    var sureness: Double { let n = sure.reduce(0) { $0 + $1.1 }; return n > 0 ? sure.reduce(0) { $0 + $1.0 * $1.1 } / n : 1 }
    @MainActor private var twice: Bool { let r = Ears.shared.ready; return second && r }
    @MainActor private var unsure: Bool { twice && !sure.isEmpty && sureness < 0.42 }
    private static let certain = 0.7

    /// The user is quiet now, and all words are here.
    @MainActor var still: Bool { guard arabic || unsure else { return true }; let n = sound.now; return arabic && n.all - n.last > 4800 && covered >= n.last }
    /// Seconds since the last sound of a voice. Only for talk that the second listener writes.
    @MainActor var quiet: Double? { guard arabic || unsure else { return nil }; let n = sound.now; return Double(n.all - n.last) / 16000 }

    private static func keep(_ b: AVAudioPCMBuffer, _ s: Sound) {
        let n = Int(b.frameLength)
        if let p = b.floatChannelData?[0] { s.add(UnsafeBufferPointer(start: p, count: n)) }
        else if let p = b.int16ChannelData?[0] { let f = (0..<n).map { Float(p[$0]) / 32768 }; f.withUnsafeBufferPointer { s.add($0) } }
    }

    /// While he talks: which language is it, and then the words so far. A sentence in clear English gives the second listener no work.
    @MainActor private func listenTwice(_ me: Int) {
        Task { @MainActor [weak self] in
            while let self, self.round == me, !self.finished, !self.closing {
                try? await Task.sleep(nanoseconds: 60_000_000)
                let n = self.sound.now
                guard self.twice, let from = n.first, n.all - from > 16000, self.round == me, !self.closing else { continue }
                if !self.arabic {
                    guard n.all - self.asked > 9600, self.sure.isEmpty || self.sureness < Listener.certain, n.last > self.asked else { continue }
                    self.asked = n.all
                    if let a = await Ears.shared.ask(self.sound.cut(), words: false), self.round == me, a.arabic > a.english, a.arabic > 0.3 { self.arabic = true }
                } else if n.last > self.covered, n.all - self.asked > 8000 || n.all - n.last > 3200 {
                    self.asked = n.all
                    // In the middle of a sentence: a quick and rough look, for the card. When he is quiet: the good one, which can be the last.
                    let rough = n.all - n.last <= 3200 && n.last > self.covered
                    let t = Task { await self.write(n.all, me, rough: rough) }
                    self.writing = rough ? nil : (n.all, t); _ = await t.value; self.writing = nil
                }
            }
        }
    }
    /// The words of all the sound until now, from the second listener.
    @discardableResult @MainActor private func write(_ upTo: Int, _ me: Int, rough: Bool = false) async -> Bool {
        guard let a = await Ears.shared.ask(sound.cut(), words: true, rough: rough), round == me, !finished else { return false }
        if !rough { covered = upTo; lastWords = a.words }
        if !closing, !a.words.isEmpty { lastText = a.words; onText?(a.words, false) }
        return true
    }

    /// Tests only: the sound as the second listener gets it.
    func dump(_ p: String) { sound.cut().withUnsafeBytes { try? Data($0).write(to: URL(fileURLWithPath: p)) } }

    /// He has finished and the first listener has all its words. Decides whose words count.
    @MainActor private func decide(_ me: Int) async {
        let t0 = Date(), n = sound.now
        let clear = !sure.isEmpty && sureness >= Listener.certain
        if twice, let from = n.first, n.last - from > 4800, !clear {
            // Each check is on the whole sentence now, so it can also take back an early guess.
            if !arabic, let a = await Ears.shared.ask(sound.cut(), words: false, limit: 2) { arabic = a.arabic > a.english && a.arabic > 0.3 }
            guard round == me else { return }
            if arabic, let w = writing, w.upTo >= n.last { _ = await w.task.value }      // it already hears all of it
            guard round == me else { return }
            if arabic, covered < n.last || lastWords.isEmpty { await write(n.all, me) }
            guard round == me else { return }
            if arabic, lastWords.isEmpty { arabic = false }
        } else { arabic = false }
        lastText = arabic ? lastWords : first
        if twice { Log.write(String(format: "words from the %@ listener, sureness %.2f, %.0f ms after the first one", arabic ? "second" : "first", sureness, Date().timeIntervalSince(t0) * 1000)) }
    }

    /// Tests: a sound file at real speed, on the way that the microphone takes.
    @MainActor private func play(_ url: URL, _ cont: AsyncStream<AnalyzerInput>.Continuation, _ fmt: AVAudioFormat) {
        guard let f = try? AVAudioFile(forReading: url), let conv = AVAudioConverter(from: f.processingFormat, to: fmt) else { return }
        let me = round, sound = sound, step = AVAudioFrameCount(f.processingFormat.sampleRate * 0.02), t0 = Date()
        Thread.detachNewThread { [weak self] in
            var k = 0
            while let self, self.round == me, self.micWanted {
                k += 1; Thread.sleep(until: t0.addingTimeInterval(Double(k) * 0.02))
                let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: step)!
                if f.framePosition < f.length { try? f.read(into: b, frameCount: step) } else { b.frameLength = step }     // then silence
                if let o = Listener.convert(b, conv, fmt) { Listener.keep(o, sound); cont.yield(AnalyzerInput(buffer: o)) }
            }
        }
    }

    static func tidy(_ s: String) -> String {
        s.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @MainActor private func end() {
        guard !finished, !closing else { return }
        closing = true
        stopMic()
        let me = round
        Task { @MainActor in
            await decide(me)
            guard round == me, !finished else { return }
            finished = true
            onText?(lastText, true)
            live = nil
            prepare()
        }
    }

    /// The key is up. The microphone runs 0.1 s more, so the last word is whole; then the final text comes through onText.
    @MainActor func stop() {
        guard let s = live, !finished, !closing else { return }
        let me = round
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard round == me, !finished else { return }
            stopMic()
            s.input?.finish()
            Task { try? await s.analyzer.finalizeAndFinishThroughEndOfInput() }
            try? await Task.sleep(nanoseconds: 700_000_000)      // safety net: use the words we have
            guard round == me else { return }
            end()
        }
    }

    @MainActor private func stopMic() {
        micWanted = false
        Mic.shared.close(self)
    }

    @MainActor func cancel() {
        round += 1
        finished = true
        if micWanted { stopMic() }
        if let s = live {
            live = nil
            s.input?.finish()
            Task { await s.analyzer.cancelAndFinishNow() }
            prepare()
        }
    }

    static func convert(_ b: AVAudioPCMBuffer, _ conv: AVAudioConverter?, _ fmt: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let conv else { return nil }
        let cap = AVAudioFrameCount(Double(b.frameLength) * fmt.sampleRate / b.format.sampleRate) + 64
        guard let o = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: cap) else { return nil }
        var used = false, err: NSError?
        conv.convert(to: o, error: &err) { _, st in
            if used { st.pointee = .noDataNow; return nil }
            used = true; st.pointee = .haveData; return b
        }
        return err == nil && o.frameLength > 0 ? o : nil
    }

    /// Test: the microphone, a dead sound device, a change while he talks, and a failure. Changes no setting of the Mac and makes no noise.
    /// With --say FILE.wav: plays it into a loopback device (no sound outside) and listens to that device as if it was the microphone.
    @MainActor static func micTest() async {
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        guard Mic.busy(Mic.current) == false else { print("the microphone is in use, no test"); return }
        let real = Mic.current, other = Mic.inputs().first { $0 != real }
        let l = Listener(locale: "en-US"); var levels = 0, text = ""
        l.onLevel = { _ in levels += 1 }; l.onText = { t, _ in text = t }
        func ready() async { l.prepare(); for _ in 0..<60 where l.ready == nil { await wait(0.05) } }
        func use(_ what: String, during: (() async -> Void)? = nil) async {
            await ready(); levels = 0; let t = Date()
            do { try l.start(); let ms = Int(Date().timeIntervalSince(t) * 1000); await during?(); levels = 0; await wait(0.6)
                print("\(levels > 5 ? "ok  " : "FAIL") \(what): opened in \(ms) ms, \(levels) sound levels, device \(Mic.shared.device), \(Int(Mic.shared.rate)) Hz")
            } catch { print("     \(what): \((error as? Mic.Why)?.words ?? "\(error)")") }
            l.cancel(); if Mic.shared.isOpen { print("FAIL the microphone is STILL ON") }
        }
        await use("first use"); await use("second use")
        // The error of 25 Dec 2026: the joined device of Apple's engine is gone.
        func engine() -> String { let e = AVAudioEngine(), f = e.inputNode.outputFormat(forBus: 0); guard f.sampleRate > 0 else { return "no format" }
            var r = "works"; if let x = TYCatch({ e.inputNode.installTap(onBus: 0, bufferSize: 1024, format: f) { _, _ in }; e.prepare(); do { try e.start(); e.stop() } catch { r = "error \((error as NSError).code)" } }) { r = "\(x)" }; return r }
        let before = engine(); let gone = Mic.dropJoined(); await wait(0.4)
        print("     Apple's engine: \(before); \(gone) joined device removed; now: \(engine())")
        await use("with the dead device")
        if let other {
            await use("another microphone while he talks") { Mic.testDevice = other; Mic.shared.deviceChanged(); await wait(0.5) }
            Mic.testDevice = nil; await use("back again")
            await ready(); try? l.start(); await wait(0.3); l.stop(); await wait(0.11); Mic.testDevice = other; Mic.shared.deviceChanged(); await wait(0.9)
            print("\(Mic.shared.isOpen ? "FAIL" : "ok  ") change just after the key is up: microphone \(Mic.shared.isOpen ? "STILL ON" : "off")"); Mic.testDevice = nil
        }
        Mic.shared.testFail = 1; await use("it does not start"); Mic.shared.testFail = nil
        Mic.testDevice = 0; await use("no microphone"); Mic.testDevice = nil
        await use("last use")
        if let i = CommandLine.arguments.firstIndex(of: "--say"), let d = other {
            for _ in 0..<40 where Mic.busy(d) { await wait(0.1) }
            guard !Mic.busy(d) else { print("     the loopback device is in use: no spoken test"); return }
            for f in CommandLine.arguments[(i + 1)...] {
                guard let p = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: f)) else { continue }
                p.currentDevice = Mic.uid(d); Mic.testDevice = d; await ready(); text = ""
                try? l.start(); await wait(0.2); p.play(); await wait(p.duration + 0.3); l.stop(); for _ in 0..<60 where !l.finished { await wait(0.05) }
                print("     heard \((f as NSString).lastPathComponent): \(text)")
            }
            Mic.testDevice = nil
        }
        print("\(Mic.current == real ? "ok  " : "FAIL") the Mac's own setting did not change")
    }
    /// Test: sound files on the way of the microphone, with both listeners. Prints the words with times.
    @MainActor static func earsTest(_ files: [String]) async {
        Log.echo = false
        let l = Listener(locale: "en-US"); l.second = true; Ears.shared.start()
        for _ in 0..<400 where !Ears.shared.ready { try? await Task.sleep(nanoseconds: 50_000_000) }
        for p in files where p.hasSuffix(".wav") {
            l.prepare(); for _ in 0..<100 where l.ready == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
            let t0 = Date(), url = URL(fileURLWithPath: p), long = (try? AVAudioFile(forReading: url)).map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0
            var up = Date.distantFuture, done = false, seen: [String] = []
            l.file = url
            l.onText = { t, f in
                if f { done = true; if let d = option("--dump") { l.dump(d + "/" + url.lastPathComponent + ".f32") }; print(String(format: "%@  %.2f s after the key is up, sureness %.2f, %@: %@", url.lastPathComponent, Date().timeIntervalSince(up), l.sureness, l.arabic ? "SECOND" : "first", t)) }
                else if seen.last != t { seen.append(t); if CommandLine.arguments.contains("--live") { print(String(format: "      %.2f %@", Date().timeIntervalSince(t0), t)) } }
            }
            do { try l.start() } catch { print("\(error)"); return }
            try? await Task.sleep(nanoseconds: UInt64((long + 0.15 + (Double(option("--hold") ?? "") ?? 0)) * 1e9)); up = Date(); l.stop()
            for _ in 0..<200 where !done { try? await Task.sleep(nanoseconds: 25_000_000) }
        }
        Ears.shared.stop()
    }
    static func languages(_ all: [String]) async -> String {
        var out: [String] = []
        for l in all { out.append("\(l): \(await AssetInventory.status(forModules: [Session(Locale(identifier: l)).transcriber]))") }
        return out.joined(separator: "\n")
    }
    static func transcribeFile(_ path: String, locale: String, words: [String] = []) async -> String {
        do {
            let s = Session(Locale(identifier: locale))
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
            guard let fmt = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [s.transcriber]),
                  let conv = AVAudioConverter(from: file.processingFormat, to: fmt) else { return "" }
            let c = AnalysisContext(); c.contextualStrings[.general] = words; try await s.analyzer.setContext(c)
            try await s.analyzer.prepareToAnalyze(in: fmt)
            let (seq, cont) = AsyncStream<AnalyzerInput>.makeStream()
            let t0 = Date(); var soundEnd = Date()
            let reader = Task { () -> String in
                var fixed = ""
                for try await r in s.transcriber.results {
                    let t = String(r.text.characters)
                    if r.isFinal { fixed += t }
                    print(String(format: "%.2fs %@ %@", Date().timeIntervalSince(t0), r.isFinal ? "FINAL" : "part ", t))
                }
                return tidy(fixed)
            }
            try await s.analyzer.start(inputSequence: seq)
            let step = AVAudioFrameCount(file.processingFormat.sampleRate * 0.05)
            while file.framePosition < file.length {
                let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: step)!
                try file.read(into: b, frameCount: step)
                if let o = convert(b, conv, fmt) { cont.yield(AnalyzerInput(buffer: o)) }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            soundEnd = Date(); cont.finish()
            try await s.analyzer.finalizeAndFinishThroughEndOfInput()
            let out = try await reader.value
            print(String(format: "final %.2fs after the sound ended: %@", Date().timeIntervalSince(soundEnd), out))
            return out
        } catch { print("error: \(error)"); return "" }
    }
}
