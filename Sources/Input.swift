import AppKit
import Carbon

/// Global hotkey with press and release (Carbon). Backup trigger: Control + Option + Command + Space.
/// (Control + Option + Space is the system "next input source" key on this Mac.)
final class HotKey {
    var onDown: (() -> Void)?
    var onUp: (() -> Void)?
    var ref: EventHotKeyRef?
    var typeRef: EventHotKeyRef?
    var onType: (() -> Void)?

    func register(keyCode: UInt32 = UInt32(kVK_Space), mods: UInt32 = UInt32(controlKey | optionKey | cmdKey)) -> Bool {
        var spec = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, ev, ud in
            guard let ev, let ud else { return noErr }
            let hk = Unmanaged<HotKey>.fromOpaque(ud).takeUnretainedValue()
            var id = EventHotKeyID()
            GetEventParameter(ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let down = GetEventKind(ev) == UInt32(kEventHotKeyPressed)
            if id.id == 2 { if down { hk.onType?() } } else if down { hk.onDown?() } else { hk.onUp?() }
            return noErr
        }, 2, &spec, me, nil)
        RegisterEventHotKey(UInt32(kVK_ANSI_T), mods, EventHotKeyID(signature: OSType(0x5459_5952), id: 2), GetApplicationEventTarget(), 0, &typeRef)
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
    var onMouseDown: (() -> Void)?
    var tap: CFMachPort?
    var talkDown = false

    func start() -> Bool {
        if tap != nil { return true }
        let mask = CGEventMask((1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.leftMouseDown.rawValue))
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
            if type == .leftMouseDown { DispatchQueue.main.async { w.onMouseDown?() }; return Unmanaged.passUnretained(event) }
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
