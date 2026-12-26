// The window's own rows: the grids as six small screens to pick from (the sixth is empty: no grid), when the grid shows,
// and the keys to hold. In each state only what does something can be pressed: with no grid the lower rows are off, with
// Always the keys are.

import AppKit

/// A small screen of this Mac's own proportions with a grid on it, and its name below. Drawn by the same guides() as the grid.
@MainActor final class GridTile: NSButton {
    let mode: Mode?
    static let shadow: CGFloat = 4   // room around the picture for the ring that marks the chosen one

    init(_ mode: Mode?, frame: NSRect) {
        self.mode = mode
        super.init(frame: frame)
        title = mode?.title ?? L("None")
        setButtonType(.radio)
        isBordered = false
        focusRingType = .exterior
    }
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    private var screen: NSRect { NSRect(x: Self.shadow, y: Self.shadow, width: bounds.width - 2 * Self.shadow, height: bounds.height - 2 * Self.shadow - 17) }
    override var focusRingMaskBounds: NSRect { screen }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: screen, xRadius: 6, yRadius: 6).fill() }

    override func draw(_ dirty: NSRect) {
        let r = screen, px = 1 / (window?.backingScaleFactor ?? 2)
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let shape = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        (dark ? NSColor(white: 0.1, alpha: 1) : .white).setFill(); r.fill()
        if let mode {
            func snap(_ v: CGFloat) -> CGFloat { (v / px).rounded() * px }
            if mode == .all || mode == .fine {
                // Sixteen squares across, not the true 216: a sign of a fine even grid, as the true one would be a flat tint.
                let step = r.width / 16
                NSColor.systemBlue.withAlphaComponent(mode == .fine ? 0.7 : 0.4).setFill()
                for x in stride(from: step, to: r.width - 1, by: step) { NSRect(x: snap(r.minX + x), y: r.minY, width: px, height: r.height).fill() }
                for y in stride(from: step, to: r.height - 1, by: step) { NSRect(x: r.minX, y: snap(r.minY + y), width: r.width, height: px).fill() }
            }
            for g in guides(mode) {
                g.color.setFill()
                NSRect(x: snap(r.minX + r.width * g.f) - px, y: r.minY, width: 2 * px, height: r.height).fill()
                NSRect(x: r.minX, y: snap(r.minY + r.height * g.f) - px, width: r.width, height: 2 * px).fill()
            }
        }
        if isHighlighted { NSColor.black.withAlphaComponent(0.15).setFill(); r.fill(using: .sourceOver) }
        NSGraphicsContext.restoreGraphicsState()
        NSColor.separatorColor.setStroke()
        shape.lineWidth = 1; shape.stroke()
        if state == .on {
            let ring = NSBezierPath(roundedRect: r.insetBy(dx: -2.5, dy: -2.5), xRadius: 8.5, yRadius: 8.5)
            NSColor.controlAccentColor.setStroke()
            ring.lineWidth = 3; ring.stroke()
        }
        let style = NSMutableParagraphStyle(); style.alignment = .center
        let name = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: state == .on ? .semibold : .regular), .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
        name.draw(in: NSRect(x: -4, y: bounds.height - 14, width: bounds.width + 8, height: 14))
    }
}

@MainActor final class SettingsRows: NSView {
    private unowned let app: App
    private var tiles: [GridTile] = []
    private let grids = NSPopUpButton(frame: .zero, pullsDown: false)
    private let shows = NSSegmentedControl(labels: [L("Always"), L("While Dragging")], trackingMode: .selectOne, target: nil, action: nil)
    private let keysButton = NSButton(title: "", target: nil, action: nil)
    private var labels: [NSTextField] = []
    private var recording = false
    private var held = NSEvent.ModifierFlags()   // everything held at once since the keys were last all up
    static let plain = UserDefaults.standard.bool(forKey: "plain")   // draft: the grid from a pop-up menu

    init(app: App) {
        self.app = app
        let W: CGFloat = 340, M: CGFloat = 20, pitch: CGFloat = 34   // the window's own (window.swift)
        let s = NSScreen.main?.frame.size ?? NSSize(width: 1728, height: 1117)
        let gap: CGFloat = 12, w = (W - 2 * M - 2 * gap) / 3, h = (w * s.height / s.width).rounded()
        let o = GridTile.shadow, tall = h + 17 + 2 * o
        let block = Self.plain ? pitch : 2 * tall + 8
        super.init(frame: NSRect(x: 0, y: 0, width: W, height: 2 * pitch + block + (Self.plain ? 0 : 10)))

        // Label and control of one row, y from the bottom, on the same lines as Open at Login below.
        func row(_ y: CGFloat, _ label: String, _ control: NSControl) {
            let l = NSTextField(labelWithString: label)
            l.font = .systemFont(ofSize: 13); l.frame = NSRect(x: M, y: y + 9, width: 100, height: 18)
            addSubview(l); labels.append(l)
            control.setAccessibilityLabel(label)
            addSubview(control)
        }
        keysButton.bezelStyle = .rounded
        keysButton.setButtonType(.pushOnPushOff)
        keysButton.frame = NSRect(x: W - M - 160, y: 4, width: 160, height: 28)
        keysButton.target = self; keysButton.action = #selector(record)
        row(0, L("Hold"), keysButton)
        shows.target = self; shows.action = #selector(pickShows)
        shows.sizeToFit()
        shows.frame.origin = NSPoint(x: W - M - shows.frame.width, y: pitch + (36 - shows.frame.height) / 2)
        row(pitch, L("Show"), shows)

        if Self.plain {
            for m in Mode.allCases { grids.addItem(withTitle: m.title) }
            grids.menu?.addItem(.separator()); grids.addItem(withTitle: L("None"))
            grids.target = self; grids.action = #selector(pickPopUp)
            grids.frame = NSRect(x: W - M - 160, y: 2 * pitch + 4, width: 160, height: 28)
            row(2 * pitch, L("Grid"), grids)
        } else {
            for (i, m) in (Mode.allCases.map { Optional($0) } + [nil]).enumerated() {
                let x = M + CGFloat(i % 3) * (w + gap) - o
                let y = 2 * pitch + 10 + (i < 3 ? tall + 8 : 0)
                let t = GridTile(m, frame: NSRect(x: x, y: y, width: w + 2 * o, height: tall))
                t.target = self; t.action = #selector(pickTile(_:))
                addSubview(t); tiles.append(t)
            }
        }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Shows the app's state, whoever changed it.
    func refresh() {
        for t in tiles { t.state = (app.on ? app.mode : nil) == t.mode ? .on : .off }
        if Self.plain { grids.selectItem(withTitle: app.on ? app.mode.title : L("None")) }
        shows.selectedSegment = app.whileDragging ? 1 : 0
        shows.isEnabled = app.on
        let keys = app.on && app.whileDragging
        if !keys { recording = false }
        keysButton.isEnabled = keys
        keysButton.title = recording ? L("Press the keys") : app.drag.hold.title
        keysButton.state = recording ? .on : .off
        for (l, on) in zip(labels, [keys, app.on, true]) { l.textColor = on ? .labelColor : .disabledControlTextColor }
        needsDisplay = true
    }

    @objc private func pickTile(_ t: GridTile) { app.set(mode: t.mode, on: t.mode != nil) }
    @objc private func pickPopUp() { let i = grids.indexOfSelectedItem; app.set(mode: Mode(rawValue: i), on: i < Mode.allCases.count) }
    @objc private func pickShows() { app.set(whileDragging: shows.selectedSegment == 1) }

    // MARK: recording the keys

    @objc private func record() {
        recording.toggle()
        held = []
        refresh()
    }

    func stopRecording() {
        guard recording else { return }
        recording = false
        refresh()
    }

    /// A key ends the recording at once; ⌃ ⌥ ⇧ ⌘ and fn alone when they are let go. Any key may serve, a bare letter too: it
    /// is taken only while something is dragged. Esc alone leaves the keys as they were.
    func takes(_ e: NSEvent) -> Bool {
        guard recording else { return false }
        let now = e.modifierFlags.intersection(Hold.mask)
        if e.type == .keyDown {
            if e.keyCode == 53 { if now.isEmpty { stopRecording() }; return true }
            if keyName(Int(e.keyCode)) != nil, let h = Hold(mods: now, key: Int(e.keyCode)) { recording = false; app.set(hold: h) }
            return true
        }
        if now.isEmpty { if let h = Hold(mods: held, key: nil) { recording = false; app.set(hold: h) } } else { held.formUnion(now) }
        return true
    }
}
