import AppKit
import AVFoundation
import Speech

/// Live speech to text on this Mac (nothing goes to a server), with Apple's DictationTranscriber.
/// Measured 22 Dec 2026: words are final about 0.05 s after the sound ends.
final class Listener {
    let locale: Locale
    let engine = AVAudioEngine()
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
                                               reportingOptions: [.volatileResults, .frequentFinalization], attributeOptions: [])
            analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        }
    }
    private var ready: Session?                 // prepared ahead, so the first word is not lost
    private var live: Session?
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
        round += 1
        let me = round
        let (seq, cont) = AsyncStream<AnalyzerInput>.makeStream()
        s.input = cont
        let node = engine.inputNode
        let mic = node.outputFormat(forBus: 0)
        guard mic.sampleRate > 0, mic.channelCount > 0 else { finished = true; throw ToolFail("No microphone found.") }
        let conv = AVAudioConverter(from: mic, to: fmt)
        converter = conv
        var lastLevel = Date.distantPast
        node.removeTap(onBus: 0)
        node.installTap(onBus: 0, bufferSize: 1024, format: mic) { [weak self] buf, _ in
            if let o = Listener.convert(buf, conv, fmt) { cont.yield(AnalyzerInput(buffer: o)) }
            guard Date().timeIntervalSince(lastLevel) > 0.04, let ch = buf.floatChannelData?[0], buf.frameLength > 0 else { return }
            lastLevel = Date()
            var sum: Float = 0
            for i in 0..<Int(buf.frameLength) { sum += ch[i] * ch[i] }
            let v = min(1, max(0, (20 * log10(max(sqrt(sum / Float(buf.frameLength)), 1e-5)) + 50) / 40))     // -50 dB..-10 dB -> 0..1
            DispatchQueue.main.async { self?.onLevel?(v) }
        }
        engine.prepare()
        do { try engine.start() } catch { finished = true; node.removeTap(onBus: 0); throw error }
        read(s, me)
        let hints = Array(words.prefix(150))
        Task {
            let c = AnalysisContext(); c.contextualStrings[.general] = hints
            try? await s.analyzer.setContext(c)
            do { try await s.analyzer.start(inputSequence: seq) } catch { Log.write("speech start failed: \(error)") }
        }
    }

    private func read(_ s: Session, _ me: Int) {
        s.reader = Task { @MainActor [weak self] in
            var fixed = ""
            do {
                for try await r in s.transcriber.results {
                    guard let self, self.round == me, !self.finished else { return }
                    let t = String(r.text.characters)
                    if r.isFinal { fixed += t; self.lastText = Listener.tidy(fixed) } else { self.lastText = Listener.tidy(fixed + t) }
                    self.onText?(self.lastText, false)
                }
            } catch { Log.write("speech ended: \(error)") }
            guard let self, self.round == me else { return }
            self.end()
        }
    }

    static func tidy(_ s: String) -> String {
        s.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func end() {
        guard !finished else { return }
        finished = true
        onText?(lastText, true)
        live = nil
        prepare()
    }

    /// The key is up. The microphone runs 0.1 s more, so the last word is whole; then the final text comes through onText.
    @MainActor func stop() {
        guard let s = live, !finished else { return }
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
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
    }

    @MainActor func cancel() {
        round += 1
        finished = true
        if let s = live {
            stopMic(); live = nil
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
