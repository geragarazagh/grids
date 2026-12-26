// Command line interface for Grids: query exact guide coordinates headless, or control the running overlay via socket.
// Run as grids-cli (symlink to Grids.app/Contents/MacOS/Grids) or as Grids with subcommands:
//
//   grids-cli lines [WxH] [--mode all|halves|golden|thirds|fine] [--json]
//   grids-cli show [all|halves|golden|thirds|fine]
//   grids-cli dragging [all|halves|golden|thirds|fine]
//   grids-cli keys ctrl+opt         pressed once the drag has begun
//   grids-cli hide | toggle
//   grids-cli login on | off
//   grids-cli status [--json]
//   grids-cli start | stop          open Grids without its window / Quit
//   grids-cli update                the window's Check for Updates…, answered by the command: installs what it finds
//   grids-cli --version | --help
//
// Every control of the window is a command (2026-12-09: the windowed apps get full command-line control beside their window,
// dev/apps.md «CLI editions»), nothing more.

import AppKit
import Security
import ServiceManagement

private let gridsCliName = "grids-cli"

private let gridsAppBundle: Bundle = {
    // executableURL, not argv[0]: run by name from PATH (the Homebrew symlink) argv[0] is the bare name, and the bundle
    // three levels above it is the current folder's, not the app's (measured 2026-11-23: version 0, settings unread).
    let real = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
    let appURL = real.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return Bundle(url: appURL) ?? .main
}()

var gridsSocketPath: String {
    var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
    let dir = confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, buf.count) > 0 ? String(cString: buf) : NSTemporaryDirectory()
    let base = dir.hasSuffix("/") ? dir : dir + "/"
    return base + (gridsAppBundle.bundleIdentifier ?? "com.geragaraza.grids") + ".sock"
}

private func gridsUnixAddress(_ path: String) -> sockaddr_un {
    var a = sockaddr_un()
    a.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8.prefix(MemoryLayout.size(ofValue: a.sun_path) - 1))
    withUnsafeMutableBytes(of: &a.sun_path) { dst in for (i, b) in bytes.enumerated() { dst[i] = b } }
    return a
}

private func gridsAnswersForItself() -> Bool {
    typealias Lookup = @convention(c) (pid_t) -> pid_t
    let me = getpid()
    if let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") {
        let r = unsafeBitCast(f, to: Lookup.self)(me)
        if r > 0 { return r == me }
    }
    return getppid() == 1
}

private func grFail(_ s: String) -> Never {
    FileHandle.standardError.write(Data((s + "\n").utf8))
    exit(1)
}

private func grJSON(_ obj: Any) -> Never {
    guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
          let text = String(data: data, encoding: .utf8) else { grFail("Could not encode JSON.") }
    print(text)
    exit(0)
}

func modeFromSlug(_ s: String) -> Mode? {
    switch s.lowercased() {
    case "all": return .all
    case "halves": return .halves
    case "golden": return .golden
    case "thirds": return .thirds
    case "fine", "8pt", "8-pt": return .fine
    default: return nil
    }
}

func modeSlug(_ m: Mode) -> String {
    switch m { case .all: "all"; case .halves: "halves"; case .golden: "golden"; case .thirds: "thirds"; case .fine: "fine" }
}

private func gridsReadSocket(_ fd: Int32, limit: Int, seconds: Double, toNewline: Bool) -> Data {
    let end = DispatchTime.now().uptimeNanoseconds + UInt64(seconds * 1e9)
    var data = Data(), buf = [UInt8](repeating: 0, count: 1024)
    while data.count < limit, !(toNewline && data.last == 10) {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now < end else { break }
        let left = end - now
        var t = timeval(tv_sec: Int(left / 1_000_000_000), tv_usec: Int32(max(1, (left % 1_000_000_000) / 1000)))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        let n = read(fd, &buf, min(buf.count, limit - data.count))
        if n <= 0 { break }
        data.append(contentsOf: buf[0..<n])
    }
    return data
}

// The control socket speaks lines: the CLI sends one command, the app answers with lines «<state> <text>» (ok, error;
// for `update` also progress, current, installing) and closes the connection after the last one.
// Calls `line` with each answer as it comes; false when no app answers (not running, or not listening yet after `wait`).
private func gridsRequest(_ command: String, wait: Double = 0, timeout: Double = 5, _ line: (String, String) -> Void) -> Bool {
    let start = DispatchTime.now().uptimeNanoseconds
    var fd: Int32 = -1
    while true {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        var a = gridsUnixAddress(gridsSocketPath)
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } } == 0
        if ok { break }
        close(fd)
        guard Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 < wait else { return false }
        usleep(100_000)   // an app just started opens its socket a moment later
    }
    defer { close(fd) }
    var noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    _ = (command + "\n").withCString { write(fd, $0, strlen($0)) }
    var pending = Data()
    let end = DispatchTime.now().uptimeNanoseconds + UInt64(timeout * 1e9)
    while true {
        let chunk = gridsReadSocket(fd, limit: 4096, seconds: Double(end - min(end, DispatchTime.now().uptimeNanoseconds)) / 1e9, toNewline: true)
        if chunk.isEmpty { break }
        pending.append(chunk)
        while let nl = pending.firstIndex(of: 10) {
            let text = String(decoding: pending[pending.startIndex..<nl], as: UTF8.self)
            pending = Data(pending[(nl + 1)...])
            let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
            line(parts.first ?? "", parts.count > 1 ? parts[1] : "")
        }
    }
    return true
}

/// One client of the control socket, answered with lines «<state> <text>»; `end` sends the last and closes.
@MainActor final class ControlReply {
    private var fd: Int32
    init(_ fd: Int32) { self.fd = fd }
    func send(_ state: String, _ text: String = "") {
        guard fd >= 0 else { return }
        let line = (text.isEmpty ? state : state + " " + text).replacingOccurrences(of: "\n", with: " ") + "\n"
        _ = line.withCString { write(fd, $0, strlen($0)) }
    }
    func end(_ state: String, _ text: String = "") { send(state, text); if fd >= 0 { close(fd); fd = -1 } }
    deinit { if fd >= 0 { close(fd) } }
}

@MainActor final class GridsControl {
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var requirement: SecRequirement?
    private var inode: ino_t = 0
    var handle: (String, ControlReply) -> Void = { _, r in r.end("error", "Unknown command.") }

    func start() {
        var me: SecCode?, staticMe: SecStaticCode?, req: SecRequirement?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &staticMe) == errSecSuccess, let staticMe,
              SecCodeCopyDesignatedRequirement(staticMe, [], &req) == errSecSuccess else { return }
        requirement = req
        let path = gridsSocketPath
        unlink(path)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var a = gridsUnixAddress(path)
        let bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } } == 0
        var st = stat()
        guard bound, chmod(path, 0o600) == 0, listen(fd, 4) == 0, lstat(path, &st) == 0 else {
            close(fd); fd = -1; unlink(path); return
        }
        inode = st.st_ino
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        s.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.accept() } }
        s.resume()
        source = s
    }

    func stop() {
        source?.cancel(); source = nil
        var st = stat()
        if fd >= 0 {
            close(fd); fd = -1
            if lstat(gridsSocketPath, &st) == 0, st.st_ino == inode { unlink(gridsSocketPath) }
        }
    }

    private func accept() {
        let c = Darwin.accept(fd, nil, nil)
        guard c >= 0 else { return }
        var noSigPipe: Int32 = 1
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let r = ControlReply(c)
        guard trusted(c) else { return r.end("error", "Refused: not \(gridsCliName).") }
        let line = String(decoding: gridsReadSocket(c, limit: 1024, seconds: 1, toNewline: true), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        handle(line, r)
    }

    private func trusted(_ c: Int32) -> Bool {
        var token = audit_token_t(), size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(c, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0, let requirement else { return false }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}

private var gridsID: String { gridsAppBundle.bundleIdentifier ?? "com.geragaraza.grids" }
private var gridsLogin: SMAppService { SMAppService.agent(plistName: "\(gridsID).login.plist") }
private var gridsVersion: String { gridsAppBundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

private func gridsOthers() -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: gridsID).filter { $0.processIdentifier != getpid() }
}

// Runs the main run loop until `done` or the time is up; true when done.
@MainActor private func gridsWait(_ seconds: Double, _ done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if done() { return true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }
    return done()
}

// Sends a command whose answer is one line; prints its text, or fails with it.
private func gridsOne(_ command: String) -> Never {
    var state = "", text = ""
    guard gridsRequest(command, { state = $0; text = $1 }) else { grFail("Grids is not running; start it first: \(gridsCliName) start") }
    guard state == "ok" else { grFail(text.isEmpty ? "No answer from Grids." : text) }
    print(text); exit(0)
}

// The running app owns its updater (the install replaces the bundle it runs from), so the check is asked of it and its
// steps are printed as they come. An installed update quits Grids and Sparkle opens the new one.
@MainActor private func gridsUpdate() -> Never {
    var last = "", lastText = "", installing: String?
    var answered = false
    for _ in 0..<30 {   // busy: another check runs (Sparkle's own, right after a launch); asked again for up to a minute
        last = ""
        answered = gridsRequest("update", timeout: 600) { state, text in
            last = state; lastText = text
            if state == "busy" { return }
            if state == "installing" {
                let p = text.split(separator: " ", maxSplits: 1).map(String.init)
                installing = p.first
                print(p.count > 1 ? p[1] : text)
            } else if state == "error" {
                FileHandle.standardError.write(Data((text + "\n").utf8))
            } else {
                print(text)
            }
            fflush(stdout)
        }
        if last != "busy" { break }
        usleep(2_000_000)
    }
    if last == "busy" { grFail(lastText) }
    guard answered else { grFail("Grids is not running; start it first: \(gridsCliName) start") }
    guard let installing else {
        if last == "current" { exit(0) }
        if last.isEmpty { grFail("No answer from Grids.") }
        if last != "error" { grFail("No more word from Grids; if it is still downloading, it installs the update by itself.") }   // an error has said so itself
        exit(1)
    }
    let plist = gridsAppBundle.bundleURL.appendingPathComponent("Contents/Info.plist")
    let before = gridsVersion
    let updated = gridsWait(120) {
        let v = (NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String) ?? before
        return v != before && gridsRequest("status") { _, _ in }
    }
    guard updated else { grFail("The update to \(installing) did not finish in 2 minutes.") }
    print("Updated to \(installing); running.")
    exit(0)
}

@MainActor func runGridsCLI(_ rawArgs: [String]) -> Bool {
    let exe = gridsAppBundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String ?? "Grids"
    let named = URL(fileURLWithPath: rawArgs[0]).lastPathComponent != exe
    let rest = Array(rawArgs.dropFirst())
    let usage = """
    Usage: \(gridsCliName) lines [WxH] [--mode all|halves|golden|thirds|fine] [--scale N] [--json]   guide coordinates of the main screen, or of a size (Grids need not run)
           \(gridsCliName) show [all|halves|golden|thirds|fine]       shows the grid for good (Always), in a mode or the one it had
           \(gridsCliName) dragging [all|halves|golden|thirds|fine]   shows it only while something is dragged with the keys held (While Dragging)
           \(gridsCliName) keys ctrl+opt                              which keys: any of fn, ctrl, opt, shift, cmd, with or without one more (cmd+shift+g, f6); pressed once the drag has begun
           \(gridsCliName) hide | toggle                              no grid (None) / none or as it was
           \(gridsCliName) login on | off                             Open at Login
           \(gridsCliName) status [--json]                            version, running, grid on the screen now, mode, when it shows, keys, Open at Login
           \(gridsCliName) start | stop                               opens Grids without its window / quits it
           \(gridsCliName) update                                     checks for an update now and installs it (Check for Updates…)
           \(gridsCliName) --version | --help
    """
    guard let cmd = rest.first else {
        if named || !gridsAnswersForItself() { print(usage); exit(0) }
        return false
    }
    switch cmd {
    case "--help", "-h":
        print(usage); exit(0)
    case "--version", "-V":
        print("Grids \(gridsVersion)"); exit(0)
    case "lines", "show", "hide", "toggle", "status", "start", "stop", "update", "dragging", "keys", "login":
        break
    default:
        // Typed in a terminal, a word it does not know (`Grids stauts`) drew a second grid over the first.
        if named || cmd.hasPrefix("--") && !["--login", "--background"].contains(cmd) || !gridsAnswersForItself() { grFail(usage) }
        return false
    }
    if gridsAnswersForItself() {
        grFail("\(gridsCliName) runs from a terminal or script, not launched as an app or launchd job.")
    }

    let tail = Array(rest.dropFirst())
    switch cmd {
    case "lines":
        var mode = Mode.all, json = false
        var sizeStr: String? = nil, asked: CGFloat?
        var i = 0
        while i < tail.count {
            switch tail[i] {
            case "--json": json = true; i += 1
            case "--scale":
                guard i + 1 < tail.count, let n = Double(tail[i + 1]), n >= 1, n <= 8 else { grFail(usage) }
                asked = CGFloat(n); i += 2
            case "--mode":
                guard i + 1 < tail.count, let m = modeFromSlug(tail[i + 1]) else { grFail(usage) }
                mode = m; i += 2
            default:
                guard sizeStr == nil, !tail[i].hasPrefix("-") else { grFail(usage) }
                sizeStr = tail[i]; i += 1
            }
        }
        // Lines are rounded as the overlay draws them, to the pixels of the screen: without a size, or with the size of one of
        // the screens. Any other size is a picture's or a canvas's and is rounded to its own units, the same on every Mac (it
        // took this Mac's half points: 458.5 in a picture 1200 wide). --scale 2 asks for half units.
        let scr = NSScreen.main ?? NSScreen.screens.first
        if scr == nil && sizeStr == nil { grFail("No screen here; give a size: \(gridsCliName) lines 1728x1117") }
        var W = scr?.frame.width ?? 0, H = scr?.frame.height ?? 0
        if let s = sizeStr {
            let parts = s.lowercased().split(separator: "x")
            // Bounded: Double() takes "inf" and "1e300", which trapped in Int(W) below and raised in JSONSerialization.
            guard parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]), w > 0, h > 0, w <= 1e9, h <= 1e9 else { grFail(usage) }
            W = CGFloat(w); H = CGFloat(h)
        }
        let screen = sizeStr == nil ? scr : NSScreen.screens.first { $0.frame.size == CGSize(width: W, height: H) }
        let scale = asked ?? screen?.backingScaleFactor ?? 1
        func snap(_ v: CGFloat) -> Double { Double((v * scale).rounded() / scale) }
        let labels: [(String, [CGFloat])] = {
            var out: [(String, [CGFloat])] = [("halves", [0.5])]
            if mode == .all || mode == .halves { out.append(("quarters", [0.25, 0.75])) }
            if mode == .all || mode == .golden { out.append(("golden", [1 - phi, phi])) }
            if mode == .all || mode == .thirds { out.append(("thirds", [1.0 / 3, 2.0 / 3])) }
            return out
        }()
        if json {
            var gDict: [String: Any] = [:]
            for (name, fs) in labels {
                gDict[name] = ["x": fs.map { snap(W * $0) }, "y": fs.map { snap(H * $0) }]
            }
            grJSON([
                "width": Double(W), "height": Double(H), "scale": Double(scale),
                "mode": modeSlug(mode), "gridStep": (mode == .all || mode == .fine) ? 8 : 0,
                "guides": gDict,
            ])
        }
        let unit = screen == nil ? "" : " pt"
        print("canvas: \(String(format: "%gx%g", W, H))\(unit) (scale \(String(format: "%g", scale))x) mode=\(modeSlug(mode))")
        for (name, fs) in labels {
            let xs = fs.map { String(format: "%g", snap(W * $0)) }.joined(separator: ", ")
            let ys = fs.map { String(format: "%g", snap(H * $0)) }.joined(separator: ", ")
            print("\(name)\tx=[\(xs)]\ty=[\(ys)]")
        }
        if mode == .all || mode == .fine { print("fine\tstep=8\(unit) (major=32\(unit))") }
        exit(0)

    case "status":
        let json = tail == ["--json"]
        guard tail.isEmpty || json else { grFail(usage) }
        var reply: String?, refusal = "No answer from Grids."
        let running = gridsRequest("status") { state, text in if state == "ok" { reply = text } else { refusal = text } }
        // Running and not answering is said, not filled in: it read «visible: no, mode: all» off a Grids that had refused.
        if running && reply == nil || !running && !gridsOthers().isEmpty { grFail("Grids is running. \(refusal)") }
        // Not running: what it will come up with, from its settings.
        func kept(_ key: String) -> Any? { CFPreferencesCopyAppValue(key as CFString, gridsID as CFString) }
        let shows = (kept("on") as? Bool ?? true) ? (kept("whileDragging") as? Bool ?? false) ? "dragging" : "always" : "none"
        let hold = (kept("hold") as? String).flatMap { Hold(raw: $0) } ?? .usual
        let parts = reply?.split(separator: " ").map(String.init) ?? ["off", kept("grid") as? String ?? "all", shows, hold.words]
        let login = gridsLogin.status == .enabled
        if json {
            var out: [String: Any] = ["version": gridsVersion, "running": running, "visible": parts.first == "on", "openAtLogin": login]
            if parts.count == 4 { out["mode"] = parts[1]; out["shows"] = parts[2]; out["keys"] = parts[3] }
            grJSON(out)
        }
        print("version: \(gridsVersion)")
        print("running: \(running ? "yes" : "no")")
        if parts.count == 4 { print("visible: \(parts[0] == "on" ? "yes" : "no")\nmode: \(parts[1])\nshows: \(parts[2])\nkeys: \(parts[3])") }
        print("openAtLogin: \(login ? "yes" : "no")")
        exit(0)

    case "show", "dragging":
        guard tail.count <= 1 else { grFail(usage) }
        // Without a mode the one it had, as the running Grids itself takes a bare «show».
        guard let m = tail.first else { gridsOne(cmd) }
        guard modeFromSlug(m) != nil else { grFail(usage) }
        gridsOne("\(cmd) \(m)")

    case "keys":
        guard tail.count == 1, let h = Hold(words: tail[0]) else { grFail(usage) }
        gridsOne("keys \(h.words)")

    case "login":
        guard tail == ["on"] || tail == ["off"] else { grFail(usage) }
        do {
            if tail == ["off"] { try gridsLogin.unregister() } else if gridsLogin.status != .requiresApproval { try gridsLogin.register() }
        } catch {
            // Off when it was off already is no fault.
            if tail == ["on"] || gridsLogin.status == .enabled { grFail("Open at Login: \(error.localizedDescription)") }
        }
        if tail == ["on"], gridsLogin.status == .requiresApproval {
            grFail("macOS wants your approval: System Settings > General > Login Items & Extensions, Grids.")
        }
        print("openAtLogin: \(gridsLogin.status == .enabled ? "yes" : "no")"); exit(0)

    case "hide", "toggle":
        guard tail.isEmpty else { grFail(usage) }
        gridsOne(cmd)

    case "start":
        guard tail.isEmpty else { grFail(usage) }
        // One that runs and does not listen yet is waited for: opened again, it would show its window.
        let up = !gridsOthers().isEmpty
        if !gridsRequest("status", wait: up ? 5 : 0, { _, _ in }) {
            if up { grFail("Grids is running and does not answer: \(gridsCliName) stop, then start.") }
            // `open`: started by LaunchServices like a double-click, a normal app process and not a child of this one.
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-g", gridsAppBundle.bundlePath, "--args", "--background"]
            do { try p.run() } catch { grFail("Grids could not be opened: \(error.localizedDescription)") }
            p.waitUntilExit()
            guard gridsRequest("status", wait: 10, { _, _ in }) else { grFail("Grids did not start.") }
        }
        print("running: yes"); exit(0)

    case "stop":
        guard tail.isEmpty else { grFail(usage) }
        gridsOthers().forEach { $0.terminate() }
        if !gridsWait(5, { gridsOthers().isEmpty }) { gridsOthers().forEach { $0.forceTerminate() } }
        guard gridsWait(5, { gridsOthers().isEmpty }) else { grFail("Grids did not quit.") }
        print("running: no"); exit(0)

    case "update":
        guard tail.isEmpty else { grFail(usage) }
        gridsUpdate()

    default:
        grFail(usage)
    }
}
