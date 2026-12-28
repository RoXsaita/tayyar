import AppKit
import AVFoundation
import CoreAudio

/// The microphone that the Mac uses now, read directly.
/// AVAudioEngine is not used: it joins the default input and output in a device of its own. When the sound devices of the Mac changed,
/// that device was gone, and every new engine in the same app got the dead one again (error '!dev', 25 Dec 2026), until a restart.
@MainActor final class Mic {
    static let shared = Mic()                   // never freed: the system calls it when a sound device changes
    enum Why: Error, Equatable { case notAllowed, none, held(String), failed(Int32)
        /// The card has one short line.
        var words: String {
            switch self {
            case .notAllowed: return "Tayyar is not allowed to use it"
            case .none: return "No microphone is connected"
            case .held(let app): return "\(app) keeps it for itself. Close it."
            case .failed: return "It did not start. Try again."
            }
        }
    }
    private(set) var device = AudioObjectID(0), rate = 0.0
    private var io: AudioDeviceIOProcID?, tap: Tap?, sawDefault = false, change: DispatchWorkItem?
    private var onChange: (() -> Void)?
    var isOpen: Bool { io != nil }
    weak var owner: AnyObject?                  // a listener that ends late must not close the microphone of the next one
    func close(_ who: AnyObject) { if owner === who { close() } }
    var testFail: Int32?                        // --mictest only

    /// One opening of the microphone. Sounds that arrive after its end are dropped.
    private final class Tap: @unchecked Sendable { let lock = NSLock(); var on = true, count = 0 }

    private static func at(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress { .init(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain) }
    private static func value<T>(_ o: AudioObjectID, _ s: AudioObjectPropertySelector, _ zero: T, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        var a = at(s, scope), v = zero, n = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(o, &a, 0, nil, &n, $0) } == noErr ? v : nil
    }
    static var testDevice: AudioObjectID?       // --mictest only
    static var current: AudioObjectID { testDevice ?? value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, AudioObjectID(0)) ?? 0 }
    private static let watched = [kAudioDevicePropertyDeviceIsAlive, kAudioDevicePropertyNominalSampleRate]

    /// Opens the microphone. `sound` is called on a thread of its own with mono sound. `changed` is called when it must be opened again.
    func open(sound: @escaping (AVAudioPCMBuffer) -> Void, changed: @escaping () -> Void) throws {
        close()
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw Why.notAllowed }
        if let e = testFail { throw Why.failed(e) }
        let d = Mic.current
        guard d != 0, let f = Mic.value(d, kAudioDevicePropertyStreamFormat, AudioStreamBasicDescription(), kAudioObjectPropertyScopeInput), f.mSampleRate > 0,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: f.mSampleRate, channels: 1, interleaved: false) else { throw Why.none }
        if let p = Mic.value(d, kAudioDevicePropertyHogMode, pid_t(-1)), p != -1, p != getpid() { throw Why.held(NSRunningApplication(processIdentifier: p)?.localizedName ?? "Another app") }
        let t = Tap()
        var id: AudioDeviceIOProcID?
        var e = AudioDeviceCreateIOProcIDWithBlock(&id, d, DispatchQueue(label: "microphone", qos: .userInteractive)) { _, input, _, _, _ in
            let b = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            // The device gives 32-bit floats. Its channels become one: a headset or a mixer can have more.
            guard let first = b.first, first.mNumberChannels > 0, first.mDataByteSize > 0 else { return }
            let n = Int(first.mDataByteSize) / 4 / Int(first.mNumberChannels)
            guard let o = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(n)), let out = o.floatChannelData?[0] else { return }
            o.frameLength = AVAudioFrameCount(n); for i in 0..<n { out[i] = 0 }
            var all = 0
            for s in b { guard let p = s.mData?.assumingMemoryBound(to: Float.self), s.mNumberChannels > 0 else { continue }
                let c = Int(s.mNumberChannels), m = min(n, Int(s.mDataByteSize) / 4 / c); all += c
                for k in 0..<c { for i in 0..<m { out[i] += p[i * c + k] } }
            }
            if all > 1 { for i in 0..<n { out[i] /= Float(all) } }
            t.lock.lock(); let on = t.on; t.count += 1; t.lock.unlock()
            if on { sound(o) }
        }
        guard e == noErr, let id else { throw Why.failed(e) }
        e = AudioDeviceStart(d, id)
        guard e == noErr else { AudioDeviceDestroyIOProcID(d, id); throw Why.failed(e) }
        io = id; tap = t; device = d; rate = f.mSampleRate; onChange = changed
        let me = Unmanaged.passUnretained(self).toOpaque()
        for s in Mic.watched { var a = Mic.at(s); AudioObjectAddPropertyListener(d, &a, Mic.heard, me) }
        if !sawDefault { sawDefault = true; var a = Mic.at(kAudioHardwarePropertyDefaultInputDevice); AudioObjectAddPropertyListener(AudioObjectID(kAudioObjectSystemObject), &a, Mic.heard, me) }
        // A microphone that is open but silent, for example after sleep. A Bluetooth headset can need two seconds.
        after(3) { [weak t] in MainActor.assumeIsolated {
            let m = Mic.shared; guard let t, m.tap === t, t.lock.withLock({ t.count }) == 0 else { return }
            Log.write("microphone: open, but no sound"); m.onChange?()
        } }
    }

    private static let heard: AudioObjectPropertyListenerProc = { _, _, _, _ in
        DispatchQueue.main.async { MainActor.assumeIsolated { Mic.shared.deviceChanged() } }
        return noErr
    }
    /// The system sends several of these for one headset. The last one counts.
    func deviceChanged() {
        change?.cancel(); guard isOpen else { return }
        let w = DispatchWorkItem { MainActor.assumeIsolated {
            let m = Mic.shared; guard m.isOpen else { return }
            if Mic.current == m.device, Mic.value(m.device, kAudioDevicePropertyDeviceIsAlive, UInt32(0)) == 1, Mic.value(m.device, kAudioDevicePropertyNominalSampleRate, 0.0) == m.rate { return }
            m.onChange?()
        } }
        change = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w)
    }

    /// Sounds since the opening.
    var count: Int { tap.map { t in t.lock.withLock { t.count } } ?? 0 }

    func close() {
        change?.cancel(); onChange = nil
        guard let id = io else { return }
        tap?.lock.withLock { tap?.on = false }
        let me = Unmanaged.passUnretained(self).toOpaque()
        for s in Mic.watched { var a = Mic.at(s); AudioObjectRemovePropertyListener(device, &a, Mic.heard, me) }
        AudioDeviceStop(device, id); AudioDeviceDestroyIOProcID(device, id)
        io = nil; tap = nil
    }

    // MARK: for --mictest

    static func busy(_ d: AudioObjectID) -> Bool { value(d, kAudioDevicePropertyDeviceIsRunningSomewhere, UInt32(0)) != 0 }
    static func uid(_ d: AudioObjectID) -> String {
        var a = at(kAudioDevicePropertyDeviceUID), n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size), s: Unmanaged<CFString>?
        AudioObjectGetPropertyData(d, &a, 0, nil, &n, &s); return s.map { $0.takeRetainedValue() as String } ?? ""
    }
    static func all() -> [AudioObjectID] {
        var a = at(kAudioHardwarePropertyDevices), n = UInt32(0); AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n)
        var d = [AudioObjectID](repeating: 0, count: Int(n) / 4); AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &d); return d
    }
    static func inputs() -> [AudioObjectID] { all().filter { d in var a = at(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput), n = UInt32(0); AudioObjectGetPropertyDataSize(d, &a, 0, nil, &n); return n > 0 && !uid(d).hasPrefix("CADefault") } }
    /// Removes the joined device that Apple's engine made in this process.
    static func dropJoined() -> Int { all().filter { uid($0).hasPrefix("CADefaultDeviceAggregate-\(getpid())") }.filter { AudioHardwareDestroyAggregateDevice($0) == noErr }.count }
}
