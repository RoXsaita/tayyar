import CoreGraphics

/// US ANSI virtual key codes.
let keyCodes: [String: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
    "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
    "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
    "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
    ".": 47, "`": 50,
    "return": 36, "enter": 36, "kp_enter": 76, "tab": 48, "space": 49, " ": 49,
    "backspace": 51, "back_space": 51, "delete": 51, "forwarddelete": 117, "del": 117,
    "escape": 53, "esc": 53,
    "left": 123, "right": 124, "down": 125, "up": 126,
    "arrowleft": 123, "arrowright": 124, "arrowdown": 125, "arrowup": 126,
    "home": 115, "end": 119, "pageup": 116, "page_up": 116, "prior": 116, "pagedown": 121, "page_down": 121, "next": 121,
    "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101,
    "f10": 109, "f11": 103, "f12": 111,
    "minus": 27, "equal": 24, "comma": 43, "period": 47, "slash": 44, "semicolon": 41, "grave": 50,
]

/// Shifted US characters -> the unshifted key.
let shiftedUS: [Character: Character] = [
    "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
    "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`",
]

/// The US key code for one ASCII character, and whether it needs shift. Nil for other characters.
func usKey(for ch: Character) -> (CGKeyCode, Bool)? {
    if ch == " " { return (49, false) }
    let s = String(ch)
    if let base = shiftedUS[ch], let c = keyCodes[String(base)] { return (c, true) }
    if s.count == 1, let a = s.unicodeScalars.first, a.isASCII {
        let low = s.lowercased()
        if let c = keyCodes[low], low.count == 1 { return (c, low != s) }
    }
    return nil
}

/// Modifier name -> (flag, key code of the left-hand key).
let modifierKeys: [String: (CGEventFlags, CGKeyCode)] = [
    "cmd": (.maskCommand, 55), "command": (.maskCommand, 55), "super": (.maskCommand, 55),
    "meta": (.maskCommand, 55), "win": (.maskCommand, 55),
    "ctrl": (.maskControl, 59), "control": (.maskControl, 59),
    "alt": (.maskAlternate, 58), "option": (.maskAlternate, 58), "opt": (.maskAlternate, 58),
    "shift": (.maskShift, 56),
    "fn": (.maskSecondaryFn, 63),
]

struct KeyCombo: Equatable {
    var flags: CGEventFlags = []
    var modCodes: [CGKeyCode] = []
    var code: CGKeyCode?          // a real key
    var char: String?             // a character with no key code, typed as text
    var label = ""

    static func == (a: KeyCombo, b: KeyCombo) -> Bool {
        a.flags == b.flags && a.modCodes == b.modCodes && a.code == b.code && a.char == b.char
    }
}

/// Parses "cmd+shift+t", "Return", "ctrl+a", "plus". Returns nil for an empty or unknown combo.
func parseCombo(_ text: String) -> KeyCombo? {
    var s = text.trimmingCharacters(in: .whitespaces)
    guard !s.isEmpty else { return nil }
    var c = KeyCombo(); c.label = s
    var parts: [String]
    if s == "+" { parts = ["+"] } else {
        if s.hasSuffix("++") { s = String(s.dropLast(2)) + "+plus" }
        parts = s.split(separator: "+", omittingEmptySubsequences: true).map(String.init)
    }
    guard let last = parts.popLast() else { return nil }
    for p in parts {
        guard let m = modifierKeys[p.lowercased()] else { return nil }
        if !c.flags.contains(m.0) { c.flags.insert(m.0); c.modCodes.append(m.1) }
    }
    var k = last.lowercased()
    if k == "plus" || k == "+" { k = "="; if !c.flags.contains(.maskShift) { c.flags.insert(.maskShift); c.modCodes.append(56) } }
    if let m = modifierKeys[k], parts.isEmpty {     // a lone modifier, e.g. "shift"
        c.code = m.1; return c
    }
    if let code = keyCodes[k] {
        c.code = code
        // An upper-case single letter means shift + letter.
        if last.count == 1, last != k, last.uppercased() == last, !c.flags.contains(.maskShift) {
            c.flags.insert(.maskShift); c.modCodes.append(56)
        }
        return c
    }
    if last.count == 1 { c.char = last; return c }
    return nil
}

/// Parses several keys separated by spaces, pressed in order: "up left down right". Nil if any part is unknown
/// or there is only one part.
func parseKeySequence(_ text: String) -> [KeyCombo]? {
    let parts = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "," }).map(String.init)
    guard parts.count > 1 else { return nil }
    var out: [KeyCombo] = []
    for p in parts {
        // "right x4 down" presses right four times.
        if let last = out.last, let m = p.wholeMatch(of: /[x×](\d{1,2})/), let n = Int(m.1), n > 0 { out += Array(repeating: last, count: min(n, 50) - 1); continue }
        guard let c = parseCombo(p) else { return nil }
        out.append(c)
    }
    return out.count > 1 && out.count <= 300 ? out : nil
}

/// Shortcuts that usually send, delete or post. They get the countdown if no confirm came first.
func isRiskyCombo(_ c: KeyCombo) -> Bool {
    guard c.flags.contains(.maskCommand) else { return false }
    switch c.code {
    case 36, 76: return true                       // cmd+return: send in Gmail, Slack, Messages
    case 51, 117: return true                      // cmd+delete: move to Trash
    case 2: return c.flags.contains(.maskShift)    // cmd+shift+d: send in Mail
    default: return false
    }
}

/// "cmd+shift+t" -> "⌘⇧T", for the label next to the arrow.
func prettyKeys(_ t: String) -> String {
    let sym = ["cmd": "⌘", "command": "⌘", "super": "⌘", "meta": "⌘", "ctrl": "⌃", "control": "⌃", "alt": "⌥", "option": "⌥",
               "opt": "⌥", "shift": "⇧", "fn": "fn ", "return": "↩", "enter": "↩", "tab": "⇥", "escape": "esc", "esc": "esc",
               "space": "space", "backspace": "⌫", "delete": "⌫", "left": "←", "right": "→", "up": "↑", "down": "↓",
               "arrowleft": "←", "arrowright": "→", "arrowup": "↑", "arrowdown": "↓"]
    return t.split(separator: "+").map { p in sym[p.lowercased()] ?? p.uppercased() }.joined()
}
