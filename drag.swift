// The keys held while something is dragged, and the watch over both. Neither needs a permission:
// - the mouse is seen by a global monitor (macOS asks for Accessibility only where keys are watched), the state of ⌃ ⌥ ⇧ ⌘
//   and fn by asking for it;
// - any other key is a Carbon hot key, registered when a drag begins and given back when the button goes up, so that it is
//   taken from nobody the rest of the time and even a bare letter may serve. Measured on macOS 27 (2026-12-26): registered
//   in the middle of a drag, it reports its press and its release; a key pressed before the drag is not told.
// Why keys at all: nobody tells what is dragged, and a grid at every drag came with files, sliders and selections too (the
// author's trial, 2026-12-26). They are pressed once the drag has begun: ⌃ before the button is a right click.

import AppKit
import Carbon.HIToolbox

struct Hold: Equatable {
    var mods: NSEvent.ModifierFlags
    var key: Int?   // virtual key code: a physical key, the same in every keyboard layout

    /// Not ⌃⌥, which it was at first: macOS tiles a window dragged with ⌥ held, ⌃ beside it or not (seen on 27, 2026-12-26).
    static let usual = Hold(checked: [.control, .shift])
    private init(checked mods: NSEvent.ModifierFlags) { self.mods = mods; key = nil }
    static let known: [(flag: NSEvent.ModifierFlags, sign: String, words: [String], carbon: Int)] = [
        (.function, "fn ", ["fn"], 0), (.control, "⌃", ["ctrl", "control"], controlKey), (.option, "⌥", ["opt", "option", "alt"], optionKey),
        (.shift, "⇧", ["shift"], shiftKey), (.command, "⌘", ["cmd", "command"], cmdKey)]
    static let mask = known.reduce(into: NSEvent.ModifierFlags()) { $0.insert($1.flag) }

    /// fn is told only by itself: arrows and F-keys carry its flag without it, and Carbon does not know it.
    init?(mods: NSEvent.ModifierFlags, key: Int?) {
        var m = mods.intersection(Hold.mask)
        if key != nil { m.remove(.function) }
        guard key != nil || !m.isEmpty, key.map({ (0...0x7F).contains($0) }) ?? true else { return nil }
        self.mods = m; self.key = key
    }

    /// As people write it in a terminal: ctrl+opt, cmd+shift+g, f6.
    init?(words: String) {
        var m = NSEvent.ModifierFlags(), k: Int?
        for w in words.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init) {
            if let one = Hold.known.first(where: { $0.words.contains(w) }) { m.insert(one.flag); continue }
            guard k == nil, let code = (0...0x7F).first(where: { keyName($0)?.lowercased() == w }) else { return nil }
            k = code
        }
        if k != nil, m.contains(.function) { return nil }
        self.init(mods: m, key: k)
    }

    var words: String { (Hold.known.filter { mods.contains($0.flag) }.map { $0.words[0] } + (key.map { [keyName($0)?.lowercased() ?? "key\($0)"] } ?? [])).joined(separator: "+") }
    var title: String {
        (Hold.known.filter { mods.contains($0.flag) }.map(\.sign).joined() + (key.map { keyName($0) ?? "?" } ?? "")).trimmingCharacters(in: .whitespaces)
    }
    var carbon: Int { Hold.known.filter { mods.contains($0.flag) }.reduce(0) { $0 | $1.carbon } }

    /// Damaged or edited by hand, the stored keys give the usual ones.
    static var stored: Hold {
        get { UserDefaults.standard.string(forKey: "hold").flatMap { Hold(raw: $0) } ?? .usual }
        set { UserDefaults.standard.set("\(newValue.mods.rawValue) \(newValue.key ?? -1)", forKey: "hold") }
    }
    init?(raw: String) {
        let p = raw.split(separator: " ").map(String.init)
        guard p.count == 2, let m = UInt(p[0]), let k = Int(p[1]) else { return nil }
        self.init(mods: NSEvent.ModifierFlags(rawValue: m), key: k < 0 ? nil : k)
    }
}

private let namedKeys: [Int: String] = [
    kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
    kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14",
    kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘",
    kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_ForwardDelete: "⌦", kVK_Delete: "⌫", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "Space"]

/// The Latin character of a key, whatever layout is on: G, not П. nil for a key that types nothing.
func keyName(_ key: Int) -> String? {
    if let name = namedKeys[key] { return name }
    guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
          let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
    let data = unsafeBitCast(raw, to: CFData.self)
    let layout = unsafeBitCast(CFDataGetBytePtr(data), to: UnsafePointer<UCKeyboardLayout>.self)
    var dead: UInt32 = 0, count = 0
    var chars = [UniChar](repeating: 0, count: 4)
    UCKeyTranslate(layout, UInt16(key), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                   OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &count, &chars)
    let s = String(utf16CodeUnits: chars, count: count).uppercased()
    return s.unicodeScalars.allSatisfy { $0.value > 32 && $0.value != 127 } && !s.isEmpty ? s : nil
}

private var onHoldKey: ((Bool) -> Void)?   // Carbon's handler is a C function and can capture nothing

/// Whether something is being dragged, in any app, with the keys held.
@MainActor final class DragWatch {
    var hold = Hold.stored { didSet { drop(); Hold.stored = hold } }
    private(set) var dragging = false   // with the keys
    var changed: () -> Void = {}
    private var monitor: Any?, moves: NSObjectProtocol?, poll: Timer?
    private var hotKey: EventHotKeyRef?, keyDown = false, handler = false

    func start() {
        guard monitor == nil else { return }
        if !handler {
            var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                         EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
            handler = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                onHoldKey?(GetEventKind(event) == UInt32(kEventHotKeyPressed))
                return noErr
            }, 2, &specs, nil, nil) == noErr
            onHoldKey = { [weak self] down in MainActor.assumeIsolated { self?.keyDown = down; self?.look() } }
        }
        // Our own window's drag is not told to a global monitor, and it is the first thing one tries the keys on.
        moves = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let moves { NotificationCenter.default.removeObserver(moves) }
        moves = nil
        drop()
    }

    /// The drag is over: the key goes back to whoever has it.
    private func drop() {
        poll?.invalidate(); poll = nil
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil; keyDown = false
        tell(false)
    }

    private func look() {
        guard monitor != nil, NSEvent.pressedMouseButtons & 1 != 0 else { return drop() }
        if poll == nil {
            // ⌃ ⌥ ⇧ ⌘ go down and up while the mouse stands still, and their events are not told without a permission; the
            // button's release can be kept from us (a panel of the system's takes it). Only while the button is down.
            let t = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
            RunLoop.main.add(t, forMode: .common)
            poll = t
            if let key = hold.key {
                RegisterEventHotKey(UInt32(key), UInt32(hold.carbon), EventHotKeyID(signature: OSType(0x4752_4944), id: 1), GetApplicationEventTarget(), 0, &hotKey)
            }
        }
        tell(hold.key != nil ? keyDown : NSEvent.modifierFlags.isSuperset(of: hold.mods))
    }

    private func tell(_ now: Bool) {
        guard now != dragging else { return }
        dragging = now
        changed()
    }
}
