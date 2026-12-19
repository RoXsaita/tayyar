import AppKit
import AVFoundation
import Carbon
import Speech

/// Live speech-to-text from the microphone, with partial results.
final class Listener {
    var recognizer: SFSpeechRecognizer?
    let engine = AVAudioEngine()
    var request: SFSpeechAudioBufferRecognitionRequest?
    var task: SFSpeechRecognitionTask?
    var onLevel: ((Float) -> Void)?
    var onText: ((String, Bool) -> Void)?    // (text, isFinal), always on the main thread
    var lastText = ""
    var finished = false

    init(locale: String) {
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale))
    }

    var onDevice: Bool { recognizer?.supportsOnDeviceRecognition ?? false }

    func start() throws {
        cancel()
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw ToolFail("Allow the microphone for Tayyar in System Settings, Privacy.") }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw ToolFail("Allow Speech Recognition for Tayyar in System Settings, Privacy.") }
        guard let rec = recognizer, rec.isAvailable else { throw ToolFail("Speech recognition is not available for this language.") }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        if rec.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        request = req; lastText = ""; finished = false
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else { throw ToolFail("No microphone input found.") }
        input.removeTap(onBus: 0)
        var lastLevel = Date.distantPast
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buf, _ in
            self?.request?.append(buf)
            // Voice level for the orb, about 25 times a second.
            guard Date().timeIntervalSince(lastLevel) > 0.04, let ch = buf.floatChannelData?[0], buf.frameLength > 0 else { return }
            lastLevel = Date()
            var sum: Float = 0
            for i in 0..<Int(buf.frameLength) { sum += ch[i] * ch[i] }
            let rms = sqrt(sum / Float(buf.frameLength))
            let v = min(1, max(0, (20 * log10(max(rms, 1e-5)) + 50) / 40))     // -50 dB..-10 dB -> 0..1
            DispatchQueue.main.async { self?.onLevel?(v) }
        }
        engine.prepare()
        try engine.start()
        task = rec.recognitionTask(with: req) { [weak self] result, error in
            guard let self else { return }
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            DispatchQueue.main.async {
                if let t = text { self.lastText = t }
                if self.finished { return }
                if isFinal || (error != nil && result == nil) {
                    self.finished = true
                    self.onText?(self.lastText, true)
                } else if let t = text {
                    self.onText?(t, false)
                }
            }
        }
    }

    /// Stop the microphone. The final text arrives through onText.
    func stop() {
        if engine.isRunning { engine.stop(); engine.inputNode.removeTap(onBus: 0) }
        request?.endAudio()
        // Safety net: if no final result comes, send the last partial as final.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, !self.finished else { return }
            self.finished = true
            self.task?.cancel()
            self.onText?(self.lastText, true)
        }
    }

    func cancel() {
        finished = true
        if engine.isRunning { engine.stop(); engine.inputNode.removeTap(onBus: 0) }
        task?.cancel(); task = nil; request = nil
    }

    /// Test: transcribe a file and print partials with times.
    static func transcribeFile(_ path: String, locale: String) async {
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: locale)) else { print("no recognizer"); return }
        let status = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        guard status == .authorized else { print("speech permission: \(status.rawValue)"); return }
        let req = SFSpeechURLRecognitionRequest(url: URL(fileURLWithPath: path))
        req.shouldReportPartialResults = true
        if rec.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        let t0 = Date()
        print("on-device: \(rec.supportsOnDeviceRecognition)")
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            var done = false
            _ = rec.recognitionTask(with: req) { r, e in
                if let r { print(String(format: "%.2fs %@ %@", Date().timeIntervalSince(t0), r.isFinal ? "FINAL" : "part ", r.bestTranscription.formattedString)) }
                if (r?.isFinal ?? false) || e != nil { if !done { done = true; if let e { print("error: \(e.localizedDescription)") }; c.resume() } }
            }
        }
    }
}

/// Global hotkey with press and release (Carbon). Backup trigger: Control + Option + Command + Space.
/// (Control + Option + Space is the system "next input source" key on this Mac.)
final class HotKey {
    var onDown: (() -> Void)?
    var onUp: (() -> Void)?
    var ref: EventHotKeyRef?

    func register(keyCode: UInt32 = UInt32(kVK_Space), mods: UInt32 = UInt32(controlKey | optionKey | cmdKey)) -> Bool {
        var spec = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, ev, ud in
            guard let ev, let ud else { return noErr }
            let hk = Unmanaged<HotKey>.fromOpaque(ud).takeUnretainedValue()
            if GetEventKind(ev) == UInt32(kEventHotKeyPressed) { hk.onDown?() } else { hk.onUp?() }
            return noErr
        }, 2, &spec, me, nil)
        let st = RegisterEventHotKey(keyCode, mods, EventHotKeyID(signature: OSType(0x5459_5952), id: 1), GetApplicationEventTarget(), 0, &ref)
        return st == noErr
    }
}

/// Watches the real keyboard (listen only): Esc, the talk key (right Option by default), and any other key press.
/// Ignores keys this app posts.
final class EscWatch {
    var onEsc: (() -> Void)?
    var onTalkKey: ((Bool) -> Void)?   // true = pressed
    var talk = TalkKey("right-option")!
    var onOtherKey: (() -> Void)?
    var tap: CFMachPort?
    var talkDown = false

    func start() -> Bool {
        if tap != nil { return true }
        let mask = CGEventMask((1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue))
        let me = Unmanaged.passUnretained(self).toOpaque()
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                eventsOfInterest: mask, callback: { _, type, event, ud in
            guard let ud else { return Unmanaged.passUnretained(event) }
            let w = Unmanaged<EscWatch>.fromOpaque(ud).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = w.tap { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            let mine = event.getIntegerValueField(.eventSourceUserData) == MAGIC
                || event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(ProcessInfo.processInfo.processIdentifier)
            if mine { return Unmanaged.passUnretained(event) }
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if type == .flagsChanged && code == w.talk.code {
                let down = event.flags.rawValue & w.talk.deviceMask != 0
                if down != w.talkDown {
                    w.talkDown = down
                    DispatchQueue.main.async { w.onTalkKey?(down) }
                }
            } else if type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                if code == 53 { DispatchQueue.main.async { w.onEsc?() } }
                else { DispatchQueue.main.async { w.onOtherKey?() } }
            } else if type == .flagsChanged {
                DispatchQueue.main.async { w.onOtherKey?() }
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: me)
        guard let tap else { return false }
        let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }
}
