// Grids: a fixed, click-through grid over the whole screen, for placing windows and panels by
// proportion in apps that have no snapping of their own. Opening the app shows its one window (settings.swift), where the
// grid is chosen and whether it always stands or comes only while something is dragged with keys held (drag.swift).
// Closing the window leaves the app working, with nothing in the Dock or the menu bar (LSUIElement).
//
// Colours are Apple's system colours (NSColor.system*, resolved by macOS for the current
// appearance), in rainbow order from the coarsest division to the finest, and the window follows the
// same order: red 1/2, orange 1/4, yellow golden ratio, green 1/3, blue 8 pt grid (8 pt is Apple's
// layout step).
// Each line is exactly 1 device pixel on a pixel boundary; a half-transparent black pixel beside it
// keeps a guide visible over light content (the 8 pt grid is meant to stay faint). Labels give the line's position in points from the top-left
// corner, exactly as drawn (a .5 means the line sits on the odd device pixel).

import AppKit

enum Mode: Int, CaseIterable {
    case all, halves, golden, thirds, fine
    var title: String {
        switch self {
        case .all: return L("All")
        case .halves: return L("Halves & Quarters")
        case .golden: return L("Golden Ratio")
        case .thirds: return L("Thirds")
        case .fine: return L("8-pt Grid")
        }
    }
}

let phi = (sqrt(5.0) - 1) / 2   // 0.618...

struct Guide { let f: CGFloat; let color: NSColor }

func guides(_ m: Mode) -> [Guide] {
    let half = [Guide(f: 0.5, color: .systemRed)]
    let quarters = [0.25, 0.75].map { Guide(f: $0, color: .systemOrange) }
    let golden = [1 - phi, phi].map { Guide(f: $0, color: .systemYellow) }
    let thirds = [1.0 / 3, 2.0 / 3].map { Guide(f: $0, color: .systemGreen) }
    switch m {
    case .all: return half + quarters + golden + thirds
    case .halves: return half + quarters
    case .golden: return half + golden
    case .thirds: return half + thirds
    case .fine: return half
    }
}

final class GridView: NSView {
    var mode = Mode.all { didSet { if mode != oldValue { needsDisplay = true } } }
    override var isFlipped: Bool { true }

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let s = window?.backingScaleFactor ?? 2, px = 1 / s
        let W = bounds.width, H = bounds.height
        let shade = NSColor.black.withAlphaComponent(0.5).cgColor
        func snap(_ v: CGFloat) -> CGFloat { (v * s).rounded() / s }   // nearest device pixel
        func fill(_ r: CGRect, _ c: CGColor) { ctx.setFillColor(c); ctx.fill(r) }

        if mode == .all || mode == .fine {
            let blue = NSColor.systemBlue
            for x in stride(from: 8, to: Int(W), by: 8) {
                fill(CGRect(x: CGFloat(x), y: 0, width: px, height: H), blue.withAlphaComponent(x % 32 == 0 ? 0.45 : 0.2).cgColor)
            }
            for y in stride(from: 8, to: Int(H), by: 8) {
                fill(CGRect(x: 0, y: CGFloat(y), width: W, height: px), blue.withAlphaComponent(y % 32 == 0 ? 0.45 : 0.2).cgColor)
            }
        }
        for g in guides(mode) {
            let x = snap(W * g.f), y = snap(H * g.f), c = g.color.cgColor
            fill(CGRect(x: x + px, y: 0, width: px, height: H), shade); fill(CGRect(x: x, y: 0, width: px, height: H), c)
            fill(CGRect(x: 0, y: y + px, width: W, height: px), shade); fill(CGRect(x: 0, y: y, width: W, height: px), c)
            badge(num(x), color: g.color, anchor: CGPoint(x: x, y: H - 3), vertical: true)
            badge(num(y), color: g.color, anchor: CGPoint(x: W - 3, y: y), vertical: false)
        }
    }

    func num(_ v: CGFloat) -> String { v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.1f", v) }

    // A small capsule in the line's own colour, like a macOS badge; text black or white,
    // whichever reads better on that colour.
    func badge(_ t: String, color: NSColor, anchor: CGPoint, vertical: Bool) {
        let c = color.usingColorSpace(.sRGB)!
        let lum = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
        let a: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: lum > 0.5 ? NSColor.black : NSColor.white]
        let str = NSAttributedString(string: t, attributes: a), sz = str.size()
        let w = sz.width + 8, h = sz.height + 2
        let r = vertical
            ? CGRect(x: anchor.x - w / 2, y: anchor.y - h, width: w, height: h)   // centred on the line, at the bottom edge
            : CGRect(x: anchor.x - w, y: anchor.y - h / 2, width: w, height: h)   // centred on the line, at the right edge
        color.setFill(); NSBezierPath(roundedRect: r, xRadius: h / 2, yRadius: h / 2).fill()
        str.draw(at: CGPoint(x: r.minX + 4, y: r.minY + 1))
    }
}

@MainActor final class App: NSObject, NSApplicationDelegate {
    private var windows: [NSWindow] = []
    private(set) var mode = UserDefaults.standard.string(forKey: "grid").flatMap(modeFromSlug) ?? .all
    private(set) var on = UserDefaults.standard.object(forKey: "on") as? Bool ?? true   // false: None
    private(set) var whileDragging = UserDefaults.standard.bool(forKey: "whileDragging")
    let drag = DragWatch()
    var visible: Bool { on && (!whileDragging || drag.dragging) }
    private let control = GridsControl()
    private var window: AppWindow?
    private var settings: SettingsRows?

    /// Every change of what is shown goes through here, from the window and from the command line.
    func set(mode: Mode? = nil, on: Bool? = nil, whileDragging: Bool? = nil, hold: Hold? = nil) {
        if let mode { self.mode = mode }
        if let on { self.on = on }
        if let whileDragging { self.whileDragging = whileDragging }
        if let hold { drag.hold = hold }
        let d = UserDefaults.standard
        d.set(modeSlug(self.mode), forKey: "grid"); d.set(self.on, forKey: "on"); d.set(self.whileDragging, forKey: "whileDragging")
        apply()
    }

    private func apply() {
        if on && whileDragging { drag.start() } else { drag.stop() }
        show()
        settings?.refresh()
    }

    private func show() {
        windows.forEach {
            ($0.contentView as? GridView)?.mode = mode
            if visible { $0.orderFrontRegardless() } else { $0.orderOut(nil) }
        }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        drag.changed = { [weak self] in self?.show() }
        build()
        apply()
        let rows = SettingsRows(app: self)
        settings = rows
        window = AppWindow(name: "Grids", github: "https://github.com/geragarazagh/grids", extra: rows, keys: { [weak rows] in rows?.takes($0) ?? false })
        window?.onLeave = { [weak rows] in rows?.stopRecording() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.build(); self?.settings?.refresh() } }
        control.handle = { [weak self] cmd, r in if let self { self.handleControl(cmd, r) } else { r.end("error", "Grids is not ready.") } }
        control.start()
    }

    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
        window?.show()
        return false
    }

    func applicationWillTerminate(_ n: Notification) { control.stop() }

    private func handleControl(_ cmd: String, _ r: ControlReply) {
        let parts = cmd.split(separator: " ").map(String.init)
        let named = parts.count > 1 ? modeFromSlug(parts[1]) : nil
        func said() -> String { !on ? "Hidden." : whileDragging ? "While dragging with \(drag.hold.words): \(modeSlug(mode))" : "Shown: \(modeSlug(mode))" }
        switch parts.first {
        case "status": return r.end("ok", "\(visible ? "on" : "off") \(modeSlug(mode)) \(!on ? "none" : whileDragging ? "dragging" : "always") \(drag.hold.words)")
        case "hide": set(on: false)
        case "toggle": set(on: !on)
        case "show": set(mode: named, on: true, whileDragging: false)
        case "dragging": set(mode: named, on: true, whileDragging: true)
        case "keys":
            guard parts.count == 2, let h = Hold(words: parts[1]) else { return r.end("error", "Unknown keys.") }
            set(hold: h)
            return r.end("ok", "Keys: \(h.words)")
        case "update": return Updates.shared.checkAsked(r)
        default: return r.end("error", "Unknown command.")
        }
        r.end("ok", said())
    }

    private func build() {
        windows.forEach { $0.orderOut(nil) }
        windows = NSScreen.screens.map { scr in
            let w = NSWindow(contentRect: scr.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.setFrame(scr.frame, display: false)
            w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false
            w.ignoresMouseEvents = true
            w.level = .screenSaver
            w.canHide = false   // closing the settings hides the app (window.swift), and the grid is to stay
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            let v = GridView(frame: CGRect(origin: .zero, size: scr.frame.size)); v.mode = mode
            w.contentView = v
            if visible { w.orderFrontRegardless() }
            return w
        }
    }
}

_ = MainActor.assumeIsolated { runGridsCLI(CommandLine.arguments) }
startInBackgroundIfAtLogin()
handOverToRunningCopy()

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let d = App(); app.delegate = d
    app.setActivationPolicy(.accessory)
    app.run()
}
