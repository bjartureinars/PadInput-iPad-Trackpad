import AppKit
import CoreGraphics
import PadInputKit

/// Keyboard + media key injection. Tracks everything it holds so `releaseAll()` can leave the system clean.
/// Never logs key codes or typed content.
final class KeyInjector: @unchecked Sendable {
    private let source = CGEventSource(stateID: .hidSystemState)
    private let lock = NSLock()
    private var mods = Set<UInt16>()
    private var held = Set<UInt16>()
    private var heldMedia = Set<UInt8>()
    private var keyboardType: Int64?            // 40 = ANSI, 41 = ISO (from the iPad layout)
    private enum RepeatTarget: Equatable { case key(UInt16), media(UInt8) }
    private var repeatTarget: RepeatTarget?
    private var repeatTimer: DispatchSourceTimer?
    private let repeatQueue = DispatchQueue(label: "PadInput.keyrepeat", qos: .userInteractive)

    // Device-independent flag + device-dependent bit per modifier keycode.
    private static let flagFor: [UInt16: UInt64] = [
        56: CGEventFlags.maskShift.rawValue | 0x2, 60: CGEventFlags.maskShift.rawValue | 0x4,
        59: CGEventFlags.maskControl.rawValue | 0x1, 62: CGEventFlags.maskControl.rawValue | 0x2000,
        58: CGEventFlags.maskAlternate.rawValue | 0x20, 61: CGEventFlags.maskAlternate.rawValue | 0x40,
        55: CGEventFlags.maskCommand.rawValue | 0x8, 54: CGEventFlags.maskCommand.rawValue | 0x10,
        63: CGEventFlags.maskSecondaryFn.rawValue, 57: CGEventFlags.maskAlphaShift.rawValue,
    ]
    private static let repeatableMedia: Set<UInt8> = [0, 1, 2, 3, 21, 22]

    /// Modifiers currently held via the iPad keyboard (for Shift/Cmd/Opt + click, drag and scroll).
    var heldFlags: CGEventFlags { lock.lock(); defer { lock.unlock() }; return currentFlags() }

    func setKeyboardType(iso: Bool) { lock.lock(); keyboardType = iso ? 41 : 40; lock.unlock() }

    /// System key-repeat timing (System Settings → Keyboard), in seconds.
    static func repeatTiming() -> (initial: Double, interval: Double) {
        func read(_ k: String, _ d: Int) -> Int {
            (CFPreferencesCopyValue(k as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Int) ?? d
        }
        return (Double(read("InitialKeyRepeat", 25)) * 0.015, Double(read("KeyRepeat", 6)) * 0.015)
    }

    private func currentFlags() -> CGEventFlags {   // caller holds lock
        CGEventFlags(rawValue: mods.reduce(0) { $0 | (Self.flagFor[$1] ?? 0) })
    }

    func key(_ code: UInt16, down: Bool) {
        lock.lock()
        if KeyboardLayout.Code.modifiers.contains(code) || code == 57 {
            if down { mods.insert(code) } else { mods.remove(code) }
            let flags = currentFlags()
            lock.unlock()
            if let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down) {
                e.type = .flagsChanged
                e.flags = flags
                e.post(tap: .cghidEventTap)
            }
            return
        }
        if down { held.insert(code) } else if held.remove(code) == nil { lock.unlock(); return }
        let flags = currentFlags()
        let kbt = keyboardType
        lock.unlock()
        post(code, down: down, flags: flags, kbt: kbt, autorepeat: false)
        if down { startRepeat(.key(code)) } else { stopRepeat(ifTarget: .key(code)) }
    }

    private func post(_ code: UInt16, down: Bool, flags: CGEventFlags, kbt: Int64?, autorepeat: Bool) {
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down) else { return }
        var f = flags
        if (123...126).contains(code) { f.insert(.maskSecondaryFn) }       // arrows carry the fn flag on real keyboards
        e.flags = f
        if let kbt { e.setIntegerValueField(.keyboardEventKeyboardType, value: kbt) }
        // Repeats are plain key-downs: events carrying the autorepeat flag were dropped by NSTextView in testing.
        _ = autorepeat
        e.post(tap: .cghidEventTap)
    }

    func media(_ key: UInt8, down: Bool) {
        lock.lock()
        if down { heldMedia.insert(key) } else if heldMedia.remove(key) == nil { lock.unlock(); return }
        lock.unlock()
        postMedia(key, down: down)
        if Self.repeatableMedia.contains(key) { if down { startRepeat(.media(key)) } else { stopRepeat(ifTarget: .media(key)) } }
    }

    private func postMedia(_ key: UInt8, down: Bool) {
        let data1 = (Int(key) << 16) | ((down ? 0xa : 0xb) << 8)
        NSEvent.otherEvent(with: .systemDefined, location: .zero,
                           modifierFlags: NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00),
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                           subtype: 8, data1: data1, data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
    }

    // MARK: Repeat — only the most recently pressed key repeats, like a real keyboard.

    private func startRepeat(_ t: RepeatTarget) {
        let timing = Self.repeatTiming()
        let timer = DispatchSource.makeTimerSource(queue: repeatQueue)
        timer.schedule(deadline: .now() + timing.initial, repeating: timing.interval, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.fireRepeat(t) }
        lock.lock(); repeatTimer?.cancel(); repeatTimer = timer; repeatTarget = t; lock.unlock()
        timer.resume()
    }

    private func stopRepeat(ifTarget t: RepeatTarget) {
        lock.lock()
        if repeatTarget == t { repeatTimer?.cancel(); repeatTimer = nil; repeatTarget = nil }
        lock.unlock()
    }

    var repeatFires = 0
    private func fireRepeat(_ t: RepeatTarget) {
        repeatFires += 1
        lock.lock(); let ok = repeatTarget == t; let flags = currentFlags(); let kbt = keyboardType; lock.unlock()
        guard ok else { return }
        switch t {
        case .key(let c): post(c, down: true, flags: flags, kbt: kbt, autorepeat: true)
        case .media(let k): postMedia(k, down: true)
        }
    }

    /// Types arbitrary text (dictation) as Unicode key events, independent of the keyboard layout. Never logs the text.
    func typeText(_ text: String) {
        // Events carry at most ~20 UTF-16 units; chunk on character boundaries so emoji/accents never split.
        var chunk = [UniChar]()
        func flush() {
            guard !chunk.isEmpty else { return }
            for down in [true, false] {
                if let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) {
                    e.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    e.flags = []                                    // never inherit modifiers held on the iPad keyboard
                    e.post(tap: .cghidEventTap)
                }
            }
            chunk.removeAll(keepingCapacity: true)
            usleep(1500)
        }
        for ch in text where ch != "\r" {
            let units = Array((ch == "\n" ? " " : String(ch)).utf16)
            if chunk.count + units.count > 18 { flush() }
            chunk.append(contentsOf: units)
        }
        flush()
    }

    /// Release every key, modifier and media key we hold.
    func releaseAll() {
        lock.lock()
        repeatTimer?.cancel(); repeatTimer = nil; repeatTarget = nil
        let keys = Array(held), media = Array(heldMedia), modifiers = Array(mods)
        held.removeAll(); heldMedia.removeAll(); mods.removeAll()
        let kbt = keyboardType
        lock.unlock()
        for c in keys { post(c, down: false, flags: [], kbt: kbt, autorepeat: false) }
        for k in media { postMedia(k, down: false) }
        for c in modifiers {
            if let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(c), keyDown: false) {
                e.type = .flagsChanged; e.flags = []; e.post(tap: .cghidEventTap)
            }
        }
    }
}
