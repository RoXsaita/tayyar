import AppKit
import QuartzCore

/// The one clear window over the whole main screen where everything of Tayyar's look is drawn:
/// the card (HUD.swift) and the flight layer (Magic.swift). It never takes a click or the focus.
/// Everything runs in Core Animation, in the window server, so no action ever waits for a picture.
/// The window is left out of the screenshots Claude sees (own app excluded), but shows in screen recordings.
@MainActor final class Stage {
    let root = CALayer()                    // top-left origin, like CGEvent coordinates
    let flight = CALayer(), front = CALayer()   // marks and pointer; the card above them
    private(set) var size: CGSize
    private(set) var usable: CGRect         // without the menu bar and the Dock, top-left origin
    var panel: NSPanel?
    var view: InkView?

    /// `film`: no window; the layers are drawn into a file instead.
    init(film: CGSize? = nil) {
        size = film ?? NSScreen.screens.first?.frame.size ?? CGSize(width: 1728, height: 1117)
        usable = CGRect(origin: .zero, size: size)
        root.isGeometryFlipped = true
        root.addSublayer(flight); root.addSublayer(front)
        if film == nil {
            Brand.scale = max(2, NSScreen.screens.first?.backingScaleFactor ?? 2)
            let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .screenSaver; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
            p.ignoresMouseEvents = true; p.hidesOnDeactivate = false; p.becomesKeyOnlyIfNeeded = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let v = InkView(frame: NSRect(origin: .zero, size: size))
            v.wantsLayer = true
            p.contentView = v
            v.layer?.addSublayer(root); v.root = flight
            panel = p; view = v
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.fit() }
            }
        }
        fit()
        panel?.orderFrontRegardless()
    }

    var onFit: [() -> Void] = []
    func fit() {
        if panel != nil, let s = NSScreen.screens.first {
            size = s.frame.size
            let v = s.visibleFrame
            usable = CGRect(x: v.minX, y: size.height - v.maxY, width: v.width, height: v.height)
            panel?.setFrame(s.frame, display: false)
            view?.frame = NSRect(origin: .zero, size: size)
        }
        still { for l in [root, flight, front] { l.frame = CGRect(origin: .zero, size: size) } }
        onFit.forEach { $0() }
    }
    /// The Dock can move while the app runs.
    func measure() {
        guard panel != nil, let s = NSScreen.screens.first else { return }
        let v = s.visibleFrame
        usable = CGRect(x: v.minX, y: size.height - v.maxY, width: v.width, height: v.height)
    }
}
