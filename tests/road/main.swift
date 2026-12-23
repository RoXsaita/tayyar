import AppKit
// Road Test: a small driving game to test held keys. It reads real key-down and key-up events, as a game does.
// roadtest OUT.json SPEED SECONDS [--front]   SPEED = road points per second at full gas. Without --front its window is behind the desktop picture.
let out = CommandLine.arguments[1], top = Double(CommandLine.arguments[2])!, secs = Double(CommandLine.arguments[3])!
let front = CommandLine.arguments.contains("--front")
struct Ev { var t: Double, code: Int, down: Bool, again: Bool }
var events: [Ev] = [], down = Set<Int>(), t0 = CACurrentMediaTime()
var y = 0.0, x = 0.0, v = 0.0, on = 0.0, off = 0.0, moving = 0.0, started: Double?
func road(_ y: Double) -> Double { y < 500 ? 0 : 190 * sin((y - 500) / 420) + 60 * sin((y - 500) / 170) - 0 }
let half = 95.0
final class App: NSApplication {
    override func sendEvent(_ e: NSEvent) {
        if e.type == .keyDown || e.type == .keyUp {
            events.append(Ev(t: CACurrentMediaTime() - t0, code: Int(e.keyCode), down: e.type == .keyDown, again: e.type == .keyDown && e.isARepeat))
            if e.type == .keyDown { down.insert(Int(e.keyCode)) } else { down.remove(Int(e.keyCode)) }
            return
        }
        if e.type == .flagsChanged { events.append(Ev(t: CACurrentMediaTime() - t0, code: Int(e.keyCode), down: !e.modifierFlags.isDisjoint(with: [.shift, .option]), again: false)); return }
        super.sendEvent(e)
    }
}
final class V: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func draw(_ r: NSRect) {
        let w = bounds.width, h = bounds.height, car = h - 110
        NSColor(white: 0.55, alpha: 1).setFill(); bounds.fill()
        let p = NSBezierPath(), mid = NSBezierPath()
        for i in 0...60 { let sy = h - Double(i) * h / 60, ry = y + (car - sy); let c = w / 2 + road(ry); i == 0 ? p.move(to: NSPoint(x: c - half, y: sy)) : p.line(to: NSPoint(x: c - half, y: sy)); i == 0 ? mid.move(to: NSPoint(x: c, y: sy)) : mid.line(to: NSPoint(x: c, y: sy)) }
        for i in (0...60).reversed() { let sy = h - Double(i) * h / 60, ry = y + (car - sy); p.line(to: NSPoint(x: w / 2 + road(ry) + half, y: sy)) }
        p.close(); NSColor(white: 0.16, alpha: 1).setFill(); p.fill(); NSColor.white.setStroke(); p.lineWidth = 4; p.stroke()
        mid.lineWidth = 4; mid.setLineDash([24, 26], count: 2, phase: -y.truncatingRemainder(dividingBy: 50)); mid.stroke()
        NSColor(red: 0.8, green: 0, blue: 0, alpha: 1).setFill(); let c = NSBezierPath(roundedRect: NSRect(x: w / 2 + x - 17, y: car - 30, width: 34, height: 60), xRadius: 8, yRadius: 8); c.fill(); NSColor.white.setStroke(); c.lineWidth = 3; c.stroke()
        let s = "ROAD TEST   up = gas, down = brake, left and right = steer\nspeed \(Int(v))   distance \(Int(y))   \(abs(x - road(y)) < half ? "on the road" : "OFF THE ROAD")   time left \(Int(secs - (started.map { CACurrentMediaTime() - $0 } ?? 0)))"
        (s as NSString).draw(at: NSPoint(x: 18, y: 14), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 17), .foregroundColor: NSColor.white, .backgroundColor: NSColor.black])
    }
}
let app = App.shared as! App
app.setActivationPolicy(front ? .regular : .accessory)
let win = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 900, height: 640), styleMask: front ? [.titled] : [.borderless], backing: .buffered, defer: false)
win.title = "Road Test"; let view = V(); win.contentView = view
if !front { win.level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopWindow)) - 1); win.ignoresMouseEvents = true }
if front { win.center(); win.makeKeyAndOrderFront(nil); win.makeFirstResponder(view); app.activate(ignoringOtherApps: true) } else { win.orderFrontRegardless() }
print("PID \(ProcessInfo.processInfo.processIdentifier) WIN \(win.windowNumber)"); fflush(stdout)
func finish() {
    let d: [String: Any] = ["onRoad": on, "offRoad": off, "distance": y, "stillDown": down.sorted(), "events": events.map { ["t": $0.t, "code": $0.code, "down": $0.down, "again": $0.again] }]
    try? JSONSerialization.data(withJSONObject: d).write(to: URL(fileURLWithPath: out)); exit(0)
}
var last = CACurrentMediaTime()
let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
    let n = CACurrentMediaTime(), dt = min(0.05, n - last); last = n
    if started == nil, !down.isEmpty { started = n }
    let goal = down.contains(126) ? top : 0
    v += (goal - v) * min(1, dt * (down.contains(125) ? 6 : goal > 0 ? 3 : 1.6)); if v < 1 { v = 0 }
    let side = (down.contains(124) ? 1.0 : 0) - (down.contains(123) ? 1.0 : 0)
    x += side * 260 * dt * min(1, v / 60); x = max(-430, min(430, x)); y += v * dt
    if v > 5 { if abs(x - road(y)) < half { on += dt } else { off += dt } }
    view.needsDisplay = true
    if let s = started, n - s > secs { finish() }
    if started == nil, n - t0 > 90 { finish() }
}
RunLoop.main.add(timer, forMode: .common)
signal(SIGTERM, SIG_IGN); let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main); term.setEventHandler { finish() }; term.resume()
app.run()
