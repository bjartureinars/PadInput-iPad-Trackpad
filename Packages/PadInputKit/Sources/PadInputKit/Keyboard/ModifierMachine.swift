import Foundation

public enum ModState: Equatable, Sendable { case up, held, oneShot, locked }

public enum ModOutput: Equatable, Sendable { case down(UInt16), up(UInt16) }

/// Sticky-modifier logic: hold = normal modifier; quick tap = applies to the next key only (one-shot);
/// double tap = locked until tapped again. Caps lock simply toggles. Pure and unit tested.
public struct ModifierMachine {
    public static let tapMaxHold = 0.35
    public static let doubleTapWindow = 0.45
    public static let capsCode: UInt16 = 57

    private struct Info {
        var downTime = 0.0
        var usedWhileHeld = false
        var tapTime = 0.0
        var armedForLock = false     // second tap of a double tap in progress
        var consumedTouch = false    // this touch only cancelled a sticky state; ignore its release
        var usedByKey = false        // one-shot already consumed by a normal key
    }
    public private(set) var states: [UInt16: ModState] = [:]
    private var info: [UInt16: Info] = [:]

    public init() {}

    public func state(_ code: UInt16) -> ModState { states[code] ?? .up }
    public var activeCodes: [UInt16] { states.filter { $0.value != .up }.map(\.key).sorted() }
    public func isActive(_ code: UInt16) -> Bool { state(code) != .up }

    public mutating func modDown(_ code: UInt16, now: Double) -> [ModOutput] {
        var i = info[code] ?? Info()
        i.downTime = now; i.usedWhileHeld = false; i.armedForLock = false; i.consumedTouch = false
        defer { info[code] = i }
        if code == Self.capsCode {
            if state(code) == .locked { states[code] = .up; i.consumedTouch = true; return [.up(code)] }
            states[code] = .locked; i.consumedTouch = true; return [.down(code)]
        }
        switch state(code) {
        case .up:
            states[code] = .held
            return [.down(code)]
        case .oneShot:
            if now - i.tapTime < Self.doubleTapWindow { i.armedForLock = true; states[code] = .held; return [] }
            states[code] = .up; i.consumedTouch = true; return [.up(code)]
        case .locked:
            states[code] = .up; i.consumedTouch = true; return [.up(code)]
        case .held:
            return []
        }
    }

    public mutating func modUp(_ code: UInt16, now: Double) -> [ModOutput] {
        guard var i = info[code] else { return [] }
        defer { info[code] = i }
        if i.consumedTouch { i.consumedTouch = false; return [] }
        guard state(code) == .held else { return [] }
        if i.armedForLock { i.armedForLock = false; states[code] = .locked; return [] }
        if i.usedWhileHeld || now - i.downTime > Self.tapMaxHold {
            states[code] = .up; return [.up(code)]
        }
        states[code] = .oneShot; i.tapTime = now; i.usedByKey = false
        return []
    }

    /// A non-modifier key went down.
    public mutating func normalKeyDown() {
        for (c, s) in states {
            if s == .held { info[c]?.usedWhileHeld = true; info[c]?.armedForLock = false }
            if s == .oneShot { info[c]?.usedByKey = true }
        }
    }

    /// A non-modifier key went up: one-shot modifiers that were applied to it are released.
    public mutating func normalKeyUp() -> [ModOutput] {
        var out = [ModOutput]()
        for (c, s) in states where s == .oneShot && info[c]?.usedByKey == true {
            states[c] = .up; out.append(.up(c))
        }
        return out.sorted { if case .up(let a) = $0, case .up(let b) = $1 { return a < b }; return false }
    }

    public mutating func releaseAll() -> [ModOutput] {
        let out = states.filter { $0.value != .up }.keys.sorted().map { ModOutput.up($0) }
        states.removeAll(); info.removeAll()
        return out
    }
}
