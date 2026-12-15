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
    var onText: ((String, Bool) -> Void)?    // (text, isFinal), always on the main thread
    var lastText = ""
    var finished = false

    init(locale: String) {
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale))
    }

    var onDevice: Bool { recognizer?.supportsOnDeviceRecognition ?? false }

    func start() throws {
        cancel()
        guard let rec = recognizer, rec.isAvailable else { throw ToolFail("Speech recognition is not available for this language.") }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        if rec.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        request = req; lastText = ""; finished = false
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buf, _ in self?.request?.append(buf) }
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

/// Global hotkey with press and release (Carbon). Default: Control + Option + Space.
final class HotKey {
    var onDown: (() -> Void)?
    var onUp: (() -> Void)?
    var ref: EventHotKeyRef?

    func register(keyCode: UInt32 = UInt32(kVK_Space), mods: UInt32 = UInt32(controlKey | optionKey)) -> Bool {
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

/// Watches the real keyboard for Esc. Ignores keys this app posts.
final class EscWatch {
    var onEsc: (() -> Void)?
    var tap: CFMachPort?

    func start() -> Bool {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        let pid = Int64(ProcessInfo.processInfo.processIdentifier)
        _ = pid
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
            if type == .keyDown, !mine,
               event.getIntegerValueField(.keyboardEventKeycode) == 53,
               event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                DispatchQueue.main.async { w.onEsc?() }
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
