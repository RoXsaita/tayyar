import AppKit
import AVFoundation
import CoreAudio
import Speech

/// The microphone of an open session. It stays open between requests, and no word is lost at the border of two of them:
/// each request has a speech session of its own, and the sound waits in `Gate` until the next session is there.
/// The sound is never saved.
@MainActor final class OpenEar {
    var onText: ((String, Bool, Double) -> Void)?       // words, final, how sure (0 to 1)
    var onLevel: ((Float) -> Void)?
    var onLost: (() -> Void)?                           // the microphone went away
    var hints: () -> [String] = { [] }
    var file: URL?                                      // tests: this sound at real speed, in place of the microphone
    let locale: Locale
    private(set) var isOpen = false
    private var now: Listener.Session?, next: Listener.Session?, making = false, gate = Gate(), round = 0, fmt: AVAudioFormat?

    init(locale: String) { self.locale = Locale(identifier: locale) }

    /// Between the microphone and the speech session of now. Holds the sound while there is none.
    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var to: AsyncStream<AnalyzerInput>.Continuation?, held: [AnalyzerInput] = [], shut = false, recent: [(AnalyzerInput, Double)] = []
        func push(_ b: AVAudioPCMBuffer) { lock.withLock { guard !shut else { return }; let i = AnalyzerInput(buffer: b)
            recent.append((i, Double(b.frameLength) / b.format.sampleRate)); while recent.count > 1, recent.reduce(0, { $0 + $1.1 }) > 0.35 { recent.removeFirst() }
            if let to { to.yield(i) } else { held.append(i); if held.count > 1500 { held.removeFirst() } } } }
        /// A word can start just when the request before it ends. After a silence the last 0.35 s go to the next request too, so its first word is whole.
        func keepLast() { lock.withLock { held = recent.map(\.0) } }
        func turn(_ c: AsyncStream<AnalyzerInput>.Continuation?) { lock.withLock { to = c; if let c { held.forEach { c.yield($0) }; held = [] } } }
        func close() { lock.withLock { shut = true; to = nil; held = []; recent = [] } }
    }

    /// Makes the next speech session ahead of time.
    func prepare() {
        guard next == nil, !making else { return }
        making = true
        Task { @MainActor in
            defer { making = false; if isOpen, now == nil, next != nil { begin() } }
            let s = Listener.Session(locale)
            guard await AssetInventory.status(forModules: [s.transcriber]) == .installed else { return }
            s.format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [s.transcriber])
            do { try await s.analyzer.prepareToAnalyze(in: s.format); fmt = s.format; next = s } catch { Log.write("open ear: \(error)") }
        }
    }

    func open() throws {
        close()
        guard let fmt, next != nil else { prepare(); throw ToolFail("Still starting. Try again in a second.") }
        gate = Gate(); round += 1; isOpen = true
        do { if let file { play(file, fmt) } else { try connect(fmt) } } catch { close(); throw error }
        begin()
    }

    private func connect(_ fmt: AVAudioFormat) throws {
        let gate = gate, me = round
        var conv: AVAudioConverter?, last = Date.distantPast        // used on the thread of the microphone only
        try Mic.shared.open(sound: { [weak self] b in
            if conv == nil { conv = AVAudioConverter(from: b.format, to: fmt) }
            if let o = Listener.convert(b, conv, fmt) { gate.push(o) }
            guard Date().timeIntervalSince(last) > 0.05, let p = b.floatChannelData?[0], b.frameLength > 0 else { return }
            last = Date()
            var sum: Float = 0; for i in 0..<Int(b.frameLength) { sum += p[i] * p[i] }
            let v = min(1, max(0, (20 * log10(max(sqrt(sum / Float(b.frameLength)), 1e-5)) + 50) / 40))
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.onLevel?(v) } }
        }, changed: { [weak self] in MainActor.assumeIsolated { self?.again(me, 0) } })
        Mic.shared.owner = self
    }
    /// The Mac uses another microphone now: go on with that one.
    private func again(_ me: Int, _ n: Int) {
        guard isOpen, round == me, let fmt else { return }
        do { try connect(fmt); Log.write("open ear: microphone changed") } catch {
            guard n < 4 else { onLost?(); return }
            after(0.3) { [weak self] in MainActor.assumeIsolated { self?.again(me, n + 1) } }
        }
    }

    private func begin() {
        guard isOpen, let s = next else { prepare(); return }
        next = nil; now = s
        let (seq, cont) = AsyncStream<AnalyzerInput>.makeStream()
        s.input = cont; gate.turn(cont)
        let words = Array(hints().prefix(150)), me = round
        Task {
            let c = AnalysisContext(); c.contextualStrings[.general] = words
            try? await s.analyzer.setContext(c)
            do { try await s.analyzer.start(inputSequence: seq) } catch { Log.write("open ear: start failed: \(error)") }
        }
        read(s, me)
        prepare()
    }

    private func read(_ s: Listener.Session, _ me: Int) {
        s.reader = Task { @MainActor [weak self] in
            var fixed = "", text = "", sure: [(Double, Double)] = []
            do {
                for try await r in s.transcriber.results {
                    guard let self, self.round == me else { return }
                    let t = String(r.text.characters)
                    if r.isFinal {
                        fixed += t; text = fixed
                        for q in r.text.runs { if let c = q.transcriptionConfidence { sure.append((c, Double(r.text[q.range].characters.count))) } }
                    } else { text = fixed + t }
                    if s === self.now { self.onText?(Listener.tidy(text), false, 0) }
                }
            } catch { Log.write("open ear: \(error)") }
            guard let self, self.round == me else { return }
            if s === self.now { self.now = nil; self.gate.turn(nil); self.begin() }      // it ended by itself: go on with a new one
            let n = sure.reduce(0) { $0 + $1.1 }
            self.onText?(Listener.tidy(text), true, n > 0 ? sure.reduce(0) { $0 + $1.0 * $1.1 } / n : 0)
        }
    }

    /// The request is over. Its last words come through onText as final, and the sound from now on belongs to the next request.
    /// `quiet`: it ended with a silence.
    func cut(quiet: Bool = true) {
        guard isOpen, let s = now else { return }
        now = nil
        gate.turn(nil); if quiet { gate.keepLast() }
        s.input?.finish()
        Task { try? await s.analyzer.finalizeAndFinishThroughEndOfInput() }
        begin()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false; round += 1
        gate.close()
        if file == nil { Mic.shared.close(self) }
        if let s = now { now = nil; s.input?.finish(); s.reader?.cancel(); Task { await s.analyzer.cancelAndFinishNow() } }
        prepare()
    }

    private func play(_ url: URL, _ fmt: AVAudioFormat) {
        guard let f = try? AVAudioFile(forReading: url), let conv = AVAudioConverter(from: f.processingFormat, to: fmt) else { return }
        let gate = gate, step = AVAudioFrameCount(f.processingFormat.sampleRate * 0.02), t0 = Date(), me = round
        Thread.detachNewThread { [weak self] in
            for k in 1...100_000 {
                Thread.sleep(until: t0.addingTimeInterval(Double(k) * 0.02))
                if k % 25 == 0, DispatchQueue.main.sync(execute: { MainActor.assumeIsolated { self?.round != me } }) { return }
                let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: step)!
                if f.framePosition < f.length { try? f.read(into: b, frameCount: step) } else { b.frameLength = step }
                if let o = Listener.convert(b, conv, fmt) { gate.push(o) }
            }
        }
    }
}

/// What other apps do with the sound now.
@MainActor enum Others {
    private static func ask<T>(_ o: AudioObjectID, _ s: AudioObjectPropertySelector, _ zero: T) -> T? {
        var a = AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain), v = zero, n = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(o, &a, 0, nil, &n, $0) } == noErr ? v : nil
    }
    private static func bundle(_ o: AudioObjectID) -> String {
        var a = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain), n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size), s: Unmanaged<CFString>?
        return AudioObjectGetPropertyData(o, &a, 0, nil, &n, &s) == noErr ? s.map { $0.takeRetainedValue() as String } ?? "" : ""
    }
    /// The apps that use the microphone, and the ones that play sound. This process is left out.
    static func now() -> (mic: [String], sound: [String]) {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain), n = UInt32(0)
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n) == noErr, n > 0 else { return ([], []) }
        var all = [AudioObjectID](repeating: 0, count: Int(n) / 4)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &all) == noErr else { return ([], []) }
        var mic: [String] = [], sound: [String] = []
        for o in all.prefix(Int(n) / 4) where ask(o, kAudioProcessPropertyPID, pid_t(0)) != getpid() {
            if ask(o, kAudioProcessPropertyIsRunningInput, UInt32(0)) == 1 { mic.append(bundle(o)) }
            if ask(o, kAudioProcessPropertyIsRunningOutput, UInt32(0)) == 1 { sound.append(bundle(o)) }
        }
        return (mic.filter(isCall), sound)
    }
    /// Apps for calls, and browsers, where a call runs in a page. A recorder of the screen or a part of macOS that listens is no call.
    static let calls = ["zoom", "teams", "facetime", "avconference", "whatsapp", "slack", "discord", "telegram", "tdesktop", "webex", "skype", "signal", "chrome", "safari", "webkit", "firefox", "edgemac", "brave", "thebrowser", "atlas"]
    static func isCall(_ b: String) -> Bool { let l = b.lowercased(); return calls.contains { l.contains($0) } }
}

extension OpenEar {
    /// Test: a sound file goes through an open session at real speed. Prints each request, how sure it is, and what was cut where. No microphone.
    static func test(_ path: String) async {
        let e = OpenEar(locale: Config.load().locale)
        e.file = URL(fileURLWithPath: path); e.prepare()
        for _ in 0..<100 { do { try e.open(); break } catch { try? await Task.sleep(nanoseconds: 100_000_000) } }
        let t0 = Date(), secs = (try? AVAudioFile(forReading: e.file!)).map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0
        var text = "", at = Date(), cutAt = Date()
        func s() -> String { String(format: "%5.2f", Date().timeIntervalSince(t0)) }
        e.onText = { t, final, sure in
            if final { print("\(s()) FINAL \(String(format: "%.2f s after the cut, sure %.2f", Date().timeIntervalSince(cutAt), sure)): \(t)") }
            else if t != text { if text.isEmpty { print("\(s()) first word") }; text = t; at = Date() }
        }
        while Date().timeIntervalSince(t0) < secs + 4 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if !text.isEmpty, Date().timeIntervalSince(at) > (OpenTalk.goesOn(text) ? 2.1 : 1.2) { print("\(s()) cut"); text = ""; cutAt = Date(); e.cut() }
        }
        e.close()
    }
}
