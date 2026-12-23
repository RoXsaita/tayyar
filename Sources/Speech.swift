import AppKit
import AVFoundation
import CoreAudio
import Speech

/// Live speech to text on this Mac (nothing goes to a server), with Apple's DictationTranscriber.
/// Measured 22 Dec 2026: words are final about 0.05 s after the sound ends.
final class Listener {
    let locale: Locale
    /// Bound to one microphone. A headset that comes or goes changes the microphone, and then a new engine is made.
    private var engine = AVAudioEngine()
    private var testFormat: AVAudioFormat?      // only --mictest: a wrong format, which raises the exception of a changed headset
    private var micWanted = false               // true only from the key press until the key is up: nothing else may open the microphone
    private var stale = false, watch: NSObjectProtocol?
    var onLevel: ((Float) -> Void)?
    var onText: ((String, Bool) -> Void)?       // (text, isFinal), always on the main thread
    var words: [String] = []                    // names that help the recogniser: apps, people, labels on the screen
    private(set) var lastText = ""
    private(set) var finished = true

    private final class Session {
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
    private var converter: AVAudioConverter?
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
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw ToolFail("Allow the microphone for Tayyar in System Settings, Privacy.") }
        guard let s = ready, let fmt = s.format else { prepare(); throw ToolFail(problem ?? "Speech is still starting. Try again in a second.") }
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

    /// Connects the microphone that the Mac uses now. AVAudioEngine raises an Objective-C exception, which ends the app,
    /// when its idea of the microphone is old. So the exception is caught, and a new engine gets a second and a third try.
    @MainActor private func openMic(_ cont: AsyncStream<AnalyzerInput>.Continuation, _ fmt: AVAudioFormat) throws {
        if let file { play(file, cont, fmt); return }
        var why: Error = ToolFail("No microphone found.")
        for n in 0..<3 {
            if n > 0 || stale { newEngine() }
            var bad: Error?
            let raised = TYCatch { do { try self.connect(cont, fmt) } catch { bad = error } }
            if raised == nil && bad == nil { if n > 0 { Log.write("microphone: new engine helped, try \(n + 1)") }; return }
            if let raised { Log.write("microphone: \(raised)") }
            why = bad ?? ToolFail("The microphone changed. Try again.")
            stale = true
        }
        throw why
    }

    private func newEngine() {
        let old = engine
        _ = TYCatch { if old.isRunning { old.stop() }; old.inputNode.removeTap(onBus: 0) }
        if let watch { NotificationCenter.default.removeObserver(watch) }
        watch = nil
        engine = AVAudioEngine(); stale = false
    }

    private func connect(_ cont: AsyncStream<AnalyzerInput>.Continuation, _ fmt: AVAudioFormat) throws {
        let node = engine.inputNode
        var mic = node.outputFormat(forBus: 0)
        if let t = testFormat { mic = t; testFormat = nil }
        guard mic.sampleRate > 0, mic.channelCount > 0 else { throw ToolFail("No microphone found.") }
        let conv = AVAudioConverter(from: mic, to: fmt)
        converter = conv
        let sound = sound
        var lastLevel = Date.distantPast
        node.removeTap(onBus: 0)
        node.installTap(onBus: 0, bufferSize: 1024, format: mic) { [weak self] buf, _ in
            if let o = Listener.convert(buf, conv, fmt) { Listener.keep(o, sound); cont.yield(AnalyzerInput(buffer: o)) }
            guard Date().timeIntervalSince(lastLevel) > 0.04, let ch = buf.floatChannelData?[0], buf.frameLength > 0 else { return }
            lastLevel = Date()
            var sum: Float = 0
            for i in 0..<Int(buf.frameLength) { sum += ch[i] * ch[i] }
            let v = min(1, max(0, (20 * log10(max(sqrt(sum / Float(buf.frameLength)), 1e-5)) + 50) / 40))     // -50 dB..-10 dB -> 0..1
            DispatchQueue.main.async { self?.onLevel?(v) }
        }
        engine.prepare()
        try engine.start()
        if watch == nil { observe() }
    }

    /// The microphone changed, for example because a headset connected. While he talks, the new one takes over in the same sentence.
    private func observe() {
        let mine = engine
        watch = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: mine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.engine === mine else { return }
                self.stale = true
                guard self.micWanted, let s = self.live, !self.finished, let cont = s.input, let fmt = s.format, !mine.isRunning else { return }
                Log.write("microphone changed while listening")
                do { try self.openMic(cont, fmt) } catch { Log.write("microphone: no new one"); self.stop() }
            }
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

    private func end() {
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

    private func stopMic() {
        micWanted = false
        if let raised = TYCatch({ if self.engine.isRunning { self.engine.stop() }; self.engine.inputNode.removeTap(onBus: 0) }) { Log.write("microphone: \(raised)"); stale = true }
    }

    @MainActor func cancel() {
        round += 1
        finished = true
        if micWanted || engine.isRunning { stopMic() }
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

    /// Test: a sound file at real speed, through the same engine. Prints the words with times.
    /// Test: the microphone changes between two uses and during one, as with a headset. Prints how many sounds came in.
    @MainActor static func micTest() async {
        func prop(_ sel: AudioObjectPropertySelector) -> AudioObjectPropertyAddress { .init(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain) }
        var dev = AudioDeviceID(0), n = UInt32(4), a = prop(kAudioHardwarePropertyDefaultInputDevice)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &dev)
        var busy = UInt32(0); n = 4; a = prop(kAudioDevicePropertyDeviceIsRunningSomewhere)
        AudioObjectGetPropertyData(dev, &a, 0, nil, &n, &busy)
        guard busy == 0 else { print("the microphone is in use, no test"); return }
        // The other microphones on this Mac, to switch to and back.
        a = prop(kAudioHardwarePropertyDevices); AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n)
        var all = [AudioDeviceID](repeating: 0, count: Int(n) / 4); AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &all)
        let other = all.first { d in
            var n = UInt32(0), a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: 0)
            AudioObjectGetPropertyDataSize(d, &a, 0, nil, &n); return d != dev && n > 0
        }
        func set(_ d: AudioDeviceID) async {
            var d = d, a = prop(kAudioHardwarePropertyDefaultInputDevice); let st = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, 4, &d)
            try? await Task.sleep(nanoseconds: 400_000_000); print("  microphone switched to device \(d), status \(st)")
        }
        let l = Listener(locale: "en-US"); var levels = 0
        l.onLevel = { _ in levels += 1 }
        func use(_ what: String, during: (() async -> Void)? = nil) async {
            l.prepare(); for _ in 0..<60 where l.ready == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
            levels = 0; let t = Date()
            do { try l.start(); let ms = Int(Date().timeIntervalSince(t) * 1000); await during?(); try? await Task.sleep(nanoseconds: 600_000_000); print("\(what): opened in \(ms) ms, \(levels) sound levels, engine rate \(Int(l.engine.inputNode.outputFormat(forBus: 0).sampleRate))") }
            catch { print("\(what): \(error)") }
            l.cancel()
        }
        await use("first use")
        await use("second use")
        l.testFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1); await use("wrong format, as after a headset change")
        await use("next use")
        if let other {
            await set(other); await use("another microphone")
            await set(dev); await use("back again")
            await use("change while listening") { await set(other) }
            await set(dev); await use("last use")
            l.prepare(); for _ in 0..<60 where l.ready == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
            try? l.start(); try? await Task.sleep(nanoseconds: 300_000_000); l.stop(); try? await Task.sleep(nanoseconds: 110_000_000)
            await set(other); try? await Task.sleep(nanoseconds: 900_000_000)
            print("change just after the key is up: microphone \(l.engine.isRunning ? "STILL ON" : "off")")
            await set(dev)
        }
        // The system stops the engine and sends this notice when the microphone goes away. A switch of the default microphone alone does not do it.
        func pulled() async { l.engine.stop(); levels = 0; NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: l.engine); try? await Task.sleep(nanoseconds: 300_000_000) }
        await use("microphone pulled out while listening") { await pulled(); print("  microphone \(l.engine.isRunning ? "on" : "OFF") again") }
        l.prepare(); for _ in 0..<60 where l.ready == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
        try? l.start(); try? await Task.sleep(nanoseconds: 300_000_000); l.stop(); try? await Task.sleep(nanoseconds: 110_000_000); await pulled()
        print("pulled out just after the key is up: microphone \(l.engine.isRunning ? "STILL ON" : "off")")
        var now = AudioDeviceID(0); n = 4; a = prop(kAudioHardwarePropertyDefaultInputDevice); AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &now)
        print("microphone before \(dev), now \(now)")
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
