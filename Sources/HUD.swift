import AppKit

/// A small click-through overlay at the top centre. It never takes focus.
/// It stays out of the screenshots Claude sees, but shows in normal screen recordings.
@MainActor final class HUD {
    let headless: Bool
    var panel: NSPanel?
    let title = NSTextField(labelWithString: "")
    let body = NSTextField(wrappingLabelWithString: "")
    var hideWork: DispatchWorkItem?

    init(headless: Bool = false) {
        self.headless = headless
        guard !headless else { return }
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 84),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.ignoresMouseEvents = true
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let v = NSVisualEffectView(frame: p.contentView!.bounds)
        v.autoresizingMask = [.width, .height]
        v.material = .hudWindow; v.state = .active; v.blendingMode = .behindWindow
        v.wantsLayer = true; v.layer?.cornerRadius = 18; v.layer?.masksToBounds = true
        p.contentView = v
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = .white
        body.font = .systemFont(ofSize: 14)
        body.textColor = NSColor(white: 0.85, alpha: 1)
        body.maximumNumberOfLines = 2
        body.lineBreakMode = .byTruncatingHead
        for f in [title, body] { f.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(f) }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 18),
            title.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -18),
            title.topAnchor.constraint(equalTo: v.topAnchor, constant: 12),
            body.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 18),
            body.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -18),
            body.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
        ])
        panel = p
    }

    func show(_ t: String, _ b: String, hideAfter: Double? = nil) {
        Log.write("hud: \(t) | \(b.prefix(120))")
        guard let p = panel else { return }
        title.stringValue = t
        body.stringValue = b
        if let s = NSScreen.main {
            let f = s.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.midX - p.frame.width / 2, y: f.maxY - p.frame.height - 10))
        }
        p.orderFrontRegardless()
        hideWork?.cancel()
        if let h = hideAfter {
            let w = DispatchWorkItem { [weak self] in self?.panel?.orderOut(nil) }
            hideWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + h, execute: w)
        }
    }

    func hide() { hideWork?.cancel(); panel?.orderOut(nil) }
}
