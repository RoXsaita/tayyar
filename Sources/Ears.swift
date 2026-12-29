import Foundation

/// The second listener, for Arabic and for Arabic mixed with English: Whisper, on this Mac, in a small process of its own (Ears/ears.c).
/// If it is missing, slow or gone, Tayyar listens as before, in one language.
@MainActor final class Ears {
    struct Answer { var arabic = 0.0, english = 0.0, ms = 0.0, words = "" }
    static let shared = Ears()
    static let model = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Tayyar/whisper-turbo-q8.bin")

    private(set) var ready = false
    private var process: Process?, input: FileHandle?, waiting: [Int32: CheckedContinuation<Answer?, Never>] = [:], id: Int32 = 0, starts = 0
    private let pipe = DispatchQueue(label: "ears")              // a write can wait for the other side: never on the main thread

    func start() {
        guard process == nil, starts < 4 else { return }
        let app = Bundle.main.bundleURL.appendingPathComponent("Contents"), tool = app.appendingPathComponent("Helpers/ears")
        guard FileManager.default.isExecutableFile(atPath: tool.path), FileManager.default.fileExists(atPath: Ears.model.path) else { Log.write("second listener: not here"); return }
        starts += 1; signal(SIGPIPE, SIG_IGN)
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = tool; p.arguments = [Ears.model.path, app.appendingPathComponent("Frameworks/ggml").path]
        p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice; p.environment = [:]
        var rest = Data()
        o.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData; if d.isEmpty { h.readabilityHandler = nil; return }
            rest.append(d)
            while let n = rest.firstIndex(of: 10) {
                let l = String(decoding: rest[rest.startIndex..<n], as: UTF8.self); rest = Data(rest[(n + 1)...])
                DispatchQueue.main.async { MainActor.assumeIsolated { Ears.shared.got(l) } }
            }
        }
        p.terminationHandler = { q in DispatchQueue.main.async { MainActor.assumeIsolated { Ears.shared.gone(q) } } }
        do { try p.run(); process = p; input = i.fileHandleForWriting } catch { Log.write("second listener: \(error.localizedDescription)") }
    }
    func stop() { starts = 99; process?.terminate() }

    private func got(_ l: String) {
        if l == "ready" { ready = true; Log.write("second listener: ready"); return }
        let f = l.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard f.count == 6, let i = Int32(f[0]), let c = waiting.removeValue(forKey: i) else { return }
        c.resume(returning: f[1] == "9" ? nil : Answer(arabic: Double(f[2]) ?? 0, english: Double(f[3]) ?? 0, ms: Double(f[4]) ?? 0, words: Ears.clean(f[5])))
    }
    private func gone(_ q: Process) {
        guard q === process else { return }
        Log.write("second listener: ended (\(q.terminationStatus))")
        process = nil; input = nil; ready = false
        for c in waiting.values { c.resume(returning: nil) }; waiting = [:]
        after(2) { MainActor.assumeIsolated { Ears.shared.start() } }
    }

    /// Which language it is, or the words of it. A newer job ends an older one, which then answers nil. Nil also after `limit` seconds.
    func ask(_ s: [Float], words: Bool, rough: Bool = false, limit: Double = 4) async -> Answer? {
        guard ready, let input else { return nil }
        id += 1; let me = id
        // How much sound Whisper looks at, in steps of 20 ms. Only multiples of 256, or all 1500: with another number it also reads
        // what the job before left in its memory, and then the answer is wrong. For the words it needs all, or it drops the start of
        // a sentence; the rough words, for the card during the talking, need less. For the language the first 10 or 15 seconds are enough. (Measured on his voice, 23 Dec 2026.)
        let look: Int32 = words ? (rough && s.count < 1000 * 320 ? 1024 : 1500) : s.count > 512 * 320 ? 768 : 512
        var d = Data(); for v in [0x53524145, me, words ? 1 : 0, 0, look, Int32(s.count)] as [Int32] { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        s.withUnsafeBytes { d.append(contentsOf: $0) }
        return await withCheckedContinuation { c in
            waiting[me] = c
            pipe.async { try? input.write(contentsOf: d) }
            after(limit) { MainActor.assumeIsolated { if let c = Ears.shared.waiting.removeValue(forKey: me) { c.resume(returning: nil) } } }
        }
    }

    /// Whisper writes some sentences that nobody said when the sound is noise, and repeats a word without end.
    static func clean(_ t: String) -> String {
        let s = t.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if ["ترجمة نانسي", "اشتركوا في القناة", "شكرا للمشاهدة", "شكراً للمشاهدة"].contains(where: s.contains) { return "" }
        var out: [Substring] = []
        for w in s.split(separator: " ") { if out.count >= 4, out.suffix(4).allSatisfy({ $0 == w }) { continue }; out.append(w) }
        return out.joined(separator: " ")
    }
}

/// The sound of one talk, 16 kHz, with the places where a voice was.
final class Sound: @unchecked Sendable {
    private let lock = NSLock(); private var s: [Float] = [], first: Int?, last = 0, floor: Float = 1
    func add(_ p: UnsafeBufferPointer<Float>) {
        var e: Float = 0; for x in p { e += x * x }; let r = sqrt(e / Float(max(1, p.count)))
        lock.lock(); defer { lock.unlock() }
        s.append(contentsOf: p)
        if r > 0.0001 { floor = min(floor * 1.002, r) }
        if r > max(0.006, floor * 3.5) { if first == nil { first = s.count - p.count }; last = s.count }
    }
    /// All of the sound, where the voice began, and where it was heard last. In samples.
    var now: (all: Int, first: Int?, last: Int) { lock.lock(); defer { lock.unlock() }; return (s.count, first, last) }
    /// From just before the voice to the end, or to just after the voice.
    func cut() -> [Float] { lock.lock(); defer { lock.unlock() }; return Array(s[max(0, (first ?? 0) - 3200)...].suffix(16000 * 300)) }
}
