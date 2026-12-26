// The app's whole interface: one small window of a fixed size, the same as in the hot key apps (#HEX, OCR) without
// the shortcut rows: icon, name, version, Check for Updates…, the app's own row if it has one, Open at Login, links, Quit. Opening the
// app shows it, closing it leaves the app working in the background, with nothing in the Dock or the menu bar.
// The same file is used by every background app with no hot key of its own (HoldQ's is the original; `keys` and `onLeave`
// are Grids').

import AppKit
import ServiceManagement

// Open at Login is a launchd agent (Contents/Library/LaunchAgents in the bundle) that passes --login:
// an app started as a login item can't otherwise tell that from being opened by hand, and only the
// second should show the window. The agent's copy only starts the app through `open` and exits,
// because launchd kills what it started when the agent is unregistered, and that would take the
// running app down with the switch.
func startInBackgroundIfAtLogin() {
    guard Array(CommandLine.arguments.dropFirst()) == ["--login"] else { return }   // exactly what the LaunchAgent passes: `grids-cli status --login` must not start the app instead
    let me = ProcessInfo.processInfo.processIdentifier
    // At login macOS may still be too busy to open anything: asked again, since nobody would see that the app is missing.
    for i in 0..<5 {
        if i > 0 { sleep(2) }
        // Opened meanwhile by somebody else: another `open` would only bring up its window.
        if NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").contains(where: { $0.processIdentifier != me }) { exit(0) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-g", Bundle.main.bundlePath, "--args", "--background"]
        if (try? p.run()) != nil { p.waitUntilExit(); if p.terminationStatus == 0 { exit(0) } }
    }
    exit(1)
}

// A second copy (the binary run by its path, the app in another folder) would draw a second grid over the first: it has the running
// one show its window and exits. Whether a window came up is looked at, not guessed from its files: the CLI edition has
// none, a copy whose bundle was moved can't be opened, a hung one shows nothing. Such a copy is quit and this one goes on.
func handOverToRunningCopy() {
    // An app opened as one is launchd's child; a command run in a terminal is the shell's.
    func launched(_ pid: pid_t) -> Bool {
        var i = proc_bsdinfo()
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &i, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 && i.pbi_ppid == 1
    }
    let me = ProcessInfo.processInfo.processIdentifier
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        .filter { $0.processIdentifier != me && !$0.isTerminated && kill($0.processIdentifier, 0) == 0 && launched($0.processIdentifier) }
    guard !others.isEmpty else { return }
    if CommandLine.arguments.contains("--background") { exit(0) }   // nobody opened it: the one that runs is enough
    let mine = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    func shows(_ pid: pid_t) -> Bool {   // an ordinary window on screen; owner and layer need no permission
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        // In front it stands over the grid (windowDidBecomeKey), the grids themselves one level lower.
        return list.contains { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && [0, AppWindow.overGrid.rawValue].contains($0[kCGWindowLayer as String] as? Int ?? -1) }
    }
    for running in others {
        // An older one is not shown to somebody who has just opened the newer.
        let its = running.bundleURL.flatMap { Bundle(url: $0) }?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? mine
        if let path = running.bundleURL?.path, mine.compare(its, options: .numeric) != .orderedDescending {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = [path]
            p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil {
                p.waitUntilExit()
                for _ in 0..<30 where p.terminationStatus == 0 { if shows(running.processIdentifier) { exit(0) }; usleep(100_000) }
            }
        }
        running.terminate()
        for _ in 0..<50 where kill(running.processIdentifier, 0) == 0 { usleep(100_000) }
        if kill(running.processIdentifier, 0) == 0 { running.forceTerminate() }
        for _ in 0..<20 where kill(running.processIdentifier, 0) == 0 { usleep(100_000) }
    }
}

// The interface is in English only (2026-11-15; ru and uk from 2026-11-08 to then): L() returns its English key.
// Wording of macOS's own terms (Open at Login, Quit, Privacy & Security) is copied from its .loctable files.
func L(_ s: String) -> String { NSLocalizedString(s, comment: "") }

// From the run loop, not from a block of the main queue: a modal alert inside such a block holds the queue until it is
// closed, and with it whatever else waits there: the login switch, Sparkle (the second blind review, 2026-12-17).
func report(_ title: String, _ details: String) {
    RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { showReport(title, details) } }
}

@MainActor private func showReport(_ title: String, _ details: String) {
    NSApp.activate(ignoringOtherApps: true)
    let a = NSAlert()
    a.messageText = title
    let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 120))
    field.string = details; field.isEditable = false; field.isSelectable = true
    field.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
    let scroll = NSScrollView(frame: field.frame); scroll.documentView = field; scroll.hasVerticalScroller = true
    a.accessoryView = scroll
    a.addButton(withTitle: "OK")
    a.addButton(withTitle: L("Copy"))
    if a.runModal() == .alertSecondButtonReturn {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString("\(title)\n\(details)", forType: .string)
    }
}

// The app's own icon, as Finder shows it now: on macOS 26+ the icon follows the theme (Assets.car), so it is fetched
// again whenever the window's appearance changes; NSApp.applicationIconImage keeps the one from launch.
final class AppIconView: NSImageView {
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); refresh() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refresh() }
    // NSWorkspace gives the icon at 32 pt and an image view never enlarges it by itself (seen at a third of the frame).
    private func refresh() {
        let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        icon.size = bounds.size
        imageScaling = .scaleProportionallyUpOrDown
        image = icon
    }
}

@MainActor final class AppWindow: NSObject, NSWindowDelegate {
    let name: String
    let github: String
    let extra: NSView?       // the app's own rows, between the version and Open at Login
    let keys: (NSEvent) -> Bool   // the rows are asked first: while they record a shortcut, Esc and ⌘W are theirs
    var onLeave: (() -> Void)?    // the window lost the keyboard or was closed
    let panel: NSPanel
    let loginSwitch = NSSwitch()
    private let loginQueue = DispatchQueue(label: "login", qos: .userInitiated)
    private var loginClicks = 0   // a status read begun before a click is stale
    var onShow: (() -> Void)?
    // The monitor's token is kept: thrown away, AppKit's observer is unreachable and `leaks` reports it (stress matrix
    // 2026-11-27). The window lives as long as the app, so it is never removed.
    private var keyMonitor: Any?

    init(name: String, github: String, extra: NSView? = nil, keys: @escaping (NSEvent) -> Bool = { _ in false }) {
        self.name = name
        self.github = github
        self.extra = extra
        self.keys = keys
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 260 + (extra?.frame.height ?? 0)),
                        styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        build()
        _ = Updates.shared   // starts the daily check
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.leaveWhenEmpty() }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] e in
            guard let self, e.window === self.panel else { return e }
            if self.keys(e) { return nil }
            guard e.type == .keyDown else { return e }
            let f = e.modifierFlags.intersection([.command, .option, .control, .shift])
            if e.keyCode == 53 && f.isEmpty || f == .command && e.characters(byApplyingModifiers: .command)?.lowercased() == "w" { self.panel.performClose(nil); return nil }
            if f == .command && e.characters(byApplyingModifiers: .command)?.lowercased() == "q" { NSApp.terminate(nil); return nil }
            return e
        }
        // Open at Login stays off until a person turns it on: an app adds nothing to their login items by itself.
        // An update started from here opens the app again by itself, which is nobody opening it.
        if !CommandLine.arguments.contains("--background") && !Updates.cameByUpdate() { show() }
    }

    func build() {
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = .moveToActiveSpace   // left open on another desktop, it comes to the one it is asked for on
        panel.autorecalculatesKeyViewLoop = true        // Tab goes as the eye does, not in the order the rows were made
        panel.hidesOnDeactivate = false
        panel.delegate = self
        panel.title = name   // for VoiceOver; the window itself shows the name under the icon
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        let v = panel.contentView!
        let W: CGFloat = 340, M: CGFloat = 20
        let up = extra?.frame.height ?? 0
        // Rows go 34 pt apart, #HEX's own pitch between its two shortcut rows; the app's row sits one pitch above Open at
        // Login (label 59 -> 93), and everything above moves up by the row, so the version keeps its 19 pt to the top row.
        if let extra { extra.frame.origin = NSPoint(x: 0, y: 84); v.addSubview(extra) }

        func text(_ s: String, _ font: NSFont, _ color: NSColor, _ frame: NSRect, _ align: NSTextAlignment) {
            let l = NSTextField(labelWithString: s)
            l.font = font; l.textColor = color; l.alignment = align; l.frame = frame
            v.addSubview(l)
        }
        // Icon, name, version and Check for Updates… keep #HEX's spacing: the button 32 pt under the version.
        let icon = AppIconView(frame: NSRect(x: (W - 64) / 2, y: 170 + up, width: 64, height: 64))
        v.addSubview(icon)
        text(name, .boldSystemFont(ofSize: 15), .labelColor, NSRect(x: M, y: 144 + up, width: W - 2 * M, height: 20), .center)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        text(version, .systemFont(ofSize: 11), .secondaryLabelColor, NSRect(x: M, y: 128 + up, width: W - 2 * M, height: 14), .center)
        let updates = NSButton(title: L("Check for Updates…"), target: Updates.shared, action: #selector(Updates.check))
        updates.bezelStyle = .rounded
        updates.controlSize = .small
        updates.font = .systemFont(ofSize: 11)
        updates.sizeToFit()
        updates.frame.origin = NSPoint(x: (W - updates.frame.width) / 2, y: 96 + up)
        v.addSubview(updates)

        text(L("Open at Login"), .systemFont(ofSize: 13), .labelColor, NSRect(x: M, y: 59, width: 236, height: 18), .left)
        loginSwitch.controlSize = .small
        loginSwitch.sizeToFit()
        loginSwitch.frame.origin = NSPoint(x: W - M - loginSwitch.frame.width + 5, y: 58)   // the switch draws 5 pt inside its frame
        loginSwitch.target = self; loginSwitch.action = #selector(loginChanged)
        loginSwitch.setAccessibilityLabel(L("Open at Login"))
        loginSwitch.isEnabled = false   // until its state is known
        v.addSubview(loginSwitch)

        var x = M
        for (label, url) in [(L("Herman Harazha"), "https://geragaraza.com"), (L("GitHub"), github)] {
            let b = NSButton(title: label, target: self, action: #selector(openLink(_:)))
            b.isBordered = false
            b.attributedTitle = NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.linkColor])
            b.toolTip = url
            b.sizeToFit()
            b.frame.origin = NSPoint(x: x, y: 20)
            v.addSubview(b)
            x += b.frame.width + 12
        }
        // A background app with no menu has no other way to be stopped.
        let quit = NSButton(title: L("Quit"), target: NSApp, action: #selector(NSApplication.terminate(_:)))
        quit.bezelStyle = .rounded
        quit.controlSize = .small
        quit.font = .systemFont(ofSize: 11)
        quit.sizeToFit()
        quit.frame.origin = NSPoint(x: W - M - quit.frame.width, y: 16)
        v.addSubview(quit)
    }

    static var isOpen: Bool { NSApp.windows.contains { $0.isVisible && $0.delegate is AppWindow } }

    func show() {
        refreshLogin()
        onShow?()
        if !panel.isVisible { panel.center() }
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(nil)   // no control is marked until Tab is pressed
        NSApp.activate(ignoringOtherApps: true)
        Updates.shared.appOpened()
    }

    /// Closing gives the front back to the app before: with only a hidden panel left the app stayed frontmost (13 and 27,
    /// 2026-12-17). An open alert or Sparkle's window keeps it.
    func windowWillClose(_ n: Notification) {
        onLeave?()
        if !hasWindow(but: panel) { NSApp.hide(nil) }
    }

    /// The same after an alert or Sparkle's window, whichever goes last. Those are not always closed, some are only ordered
    /// out, so it is asked when a window loses the keyboard, and a moment later: Sparkle changes one window for another.
    private func leaveWhenEmpty() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, NSApp.isActive, !self.hasWindow(but: nil) else { return }
            NSApp.hide(nil)
        }
    }

    private func hasWindow(but gone: NSWindow?) -> Bool {
        NSApp.windows.contains { $0.isVisible && $0 !== gone && $0.styleMask.contains(.titled) }
    }

    /// While one chooses in it, the window stands over the grid, whose lines ran across its controls; behind other windows it
    /// is an ordinary one.
    nonisolated static let overGrid = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
    func windowDidResignKey(_ n: Notification) { panel.level = .normal; onLeave?() }
    func windowDidBecomeKey(_ n: Notification) { panel.level = Self.overGrid; refreshLogin(); onShow?() }

    /// `status` is a synchronous XPC call to smd: on the main thread it held the window up to 2 s in a test machine each
    /// time it showed or became key (stress matrix 2026-11-27; the same fault in STT and Retyper). Asked off the main
    /// thread, the switch set after.
    func refreshLogin() {
        let plist = "\(Bundle.main.bundleIdentifier ?? "").login.plist"
        let clicks = loginClicks
        loginQueue.async { [weak self] in
            let on = SMAppService.agent(plistName: plist).status == .enabled
            DispatchQueue.main.async {
                guard let self, self.loginClicks == clicks else { return }
                self.setLogin(on)
            }
        }
    }

    private func setLogin(_ on: Bool) {
        loginSwitch.state = on ? .on : .off
        loginSwitch.isEnabled = true
    }

    @objc func openLink(_ b: NSButton) {
        if let s = b.toolTip, let u = URL(string: s) { NSWorkspace.shared.open(u) }
    }

    /// Off the main thread like the status: register and unregister are calls to the same smd, and ⌘Q waits on main.
    /// When macOS wants the person's approval, its own list in System Settings opens, where that is given.
    @objc func loginChanged() {
        loginClicks += 1
        let clicks = loginClicks, want = loginSwitch.state == .on
        let plist = "\(Bundle.main.bundleIdentifier ?? "").login.plist"
        loginQueue.async { [weak self] in
            let login = SMAppService.agent(plistName: plist)
            var failure: String?
            do {
                if !want { try login.unregister() } else if login.status != .requiresApproval { try login.register() }
            } catch { failure = error.localizedDescription }
            let status = login.status
            DispatchQueue.main.async {
                guard let self, self.loginClicks == clicks else { return }
                self.setLogin(status == .enabled)
                if want && status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                } else if let failure {
                    report("\(self.name): \(L("Open at Login"))", failure)
                }
            }
        }
    }
}
