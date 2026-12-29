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

/// Watches the real keyboard (listen only): Esc, the talk key (right Command by default), and any other key press.
/// Ignores keys this app posts.
/// One task at a time has the real screen, also when the tasks are in two Tayyar processes (the app, and a task from a script). The system gives the lock back when a process ends.
@MainActor enum ScreenLock {
    static var path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Tayyar/screen.lock").path
    static var testing = false
    private static var fd: Int32 = -1, count = 0
    static func take() -> Bool {
        if count > 0 { count += 1; return true }
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let f = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard f >= 0 else { return false }
        guard flock(f, LOCK_EX | LOCK_NB) == 0 else { close(f); return false }
        fd = f; count = 1; return true
    }
    static func give() { guard count > 0 else { return }; count -= 1; if count == 0 { close(fd); fd = -1 } }
    /// The other task may just be stopping, because the user pressed the talk key.
    static func wait(_ s: Double) async -> Bool {
        let end = Date().addingTimeInterval(s)
        while !Task.isCancelled { if take() { return true }; if Date() > end { return false }; try? await Task.sleep(nanoseconds: 50_000_000) }
        return false
    }
    static let busy = "Another task has the screen. Try again when it is done."
}

final class EscWatch {
    var onEsc: (() -> Void)?
    var onTalkKey: ((Bool) -> Void)?   // true = pressed
    var talk = TalkKey("right-command")!
    var onOtherKey: (() -> Void)?
    var onMouseDown: (() -> Void)?
    var tap: CFMachPort?
    var talkDown = false
    var took = false                   // a task from a script: the user stopped it, for good

    func start() -> Bool {
        if tap != nil { return true }
        let mask = CGEventMask((1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.leftMouseDown.rawValue))
        let me = Unmanaged.passUnretained(self).toOpaque()
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                eventsOfInterest: mask, callback: { _, type, event, ud in
            guard let ud else { return Unmanaged.passUnretained(event) }
            let w = Unmanaged<EscWatch>.fromOpaque(ud).takeUnretainedValue()
            w.handle(type, event)
            return Unmanaged.passUnretained(event)
        }, userInfo: me)
        guard let tap else { return false }
        let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return
        }
        let mine = event.getIntegerValueField(.eventSourceUserData) == MAGIC
            || event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(ProcessInfo.processInfo.processIdentifier)
        if mine { return }
        if type == .leftMouseDown { DispatchQueue.main.async { self.onMouseDown?() }; return }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .flagsChanged && code == talk.code {
            let down = event.flags.rawValue & talk.deviceMask != 0
            if down != talkDown {
                talkDown = down
                DispatchQueue.main.async { self.onTalkKey?(down) }
            }
        } else if type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            if code == 53 { DispatchQueue.main.async { self.onEsc?() } }
            else { DispatchQueue.main.async { self.onOtherKey?() } }
        } else if type == .flagsChanged {
            DispatchQueue.main.async { self.onOtherKey?() }
        }
    }
}
