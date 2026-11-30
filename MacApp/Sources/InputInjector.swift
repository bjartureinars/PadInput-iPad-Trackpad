import Foundation
import CoreGraphics
import ApplicationServices
import PadInputKit

/// All CGEvent injection lives here. Never logs input content.
final class InputInjector: @unchecked Sendable {
    private let source = CGEventSource(stateID: .hidSystemState)
    let keys = KeyInjector()
    /// 0 = follow the system setting, 1 = natural, 2 = traditional (set from the iPad's tuning).
    var scrollDirection = 0
    private let lock = NSLock()
    private var _paused = false
    private var displays: [CGRect] = []
    private var leftHeld = false, rightHeld = false
    private var scrollOpen = false, momentumOpen = false
    private var remX = 0.0, remY = 0.0

    var paused: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _paused }
        set { lock.lock(); _paused = newValue; lock.unlock(); if newValue { releaseAll() } }
    }

    init() {
        refreshDisplays()
        CGDisplayRegisterReconfigurationCallback({ _, _, ctx in
            guard let ctx else { return }
            Unmanaged<InputInjector>.fromOpaque(ctx).takeUnretainedValue().refreshDisplays()
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    static var accessibilityGranted: Bool { AXIsProcessTrusted() }
    private var enabled: Bool { !paused && InputInjector.accessibilityGranted }

    /// System "Natural scrolling" setting (defaults to on when unset).
    static var naturalScrolling: Bool {
        (CFPreferencesCopyValue("com.apple.swipescrolldirection" as CFString, kCFPreferencesAnyApplication,
                                kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Bool) ?? true
    }

    func refreshDisplays() {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        let rects = ids.prefix(Int(count)).map { CGDisplayBounds($0) }
        lock.lock(); displays = rects; lock.unlock()
    }

    func handle(_ e: GestureEvent) {
        guard enabled else { return }
        switch e {
        case .pointerMove(let dx, let dy): movePointer(dx: dx, dy: dy, dragging: false)
        case .drag(let dx, let dy): movePointer(dx: dx, dy: dy, dragging: true)
        case .buttonDown(let b, let n): button(b, down: true, count: n)
        case .buttonUp(let b, let n): button(b, down: false, count: n)
        case .scroll(let dx, let dy, let p): scroll(dx: dx, dy: dy, scrollPhase: p == .began ? 1 : p == .changed ? 2 : 4, momentumPhase: 0)
        case .momentum(let dx, let dy, let p): scroll(dx: dx, dy: dy, scrollPhase: 0, momentumPhase: p == .begin ? 1 : p == .continue ? 2 : 3)
        case .grab: break                       // feedback for the iPad only; the button events carry the input
        case .swipe3(let d):
            switch d {
            case .up: SystemShortcuts.perform(.missionControl, source: source)
            case .down: SystemShortcuts.perform(.appExpose, source: source)
            case .left: SystemShortcuts.perform(.spaceRight, source: source)   // fingers left -> next Space on the right
            case .right: SystemShortcuts.perform(.spaceLeft, source: source)
            }
        }
    }

    func handleKeyboard(_ m: Message) {
        guard enabled else { return }
        switch m {
        case .key(let code, let down): keys.key(code, down: down)
        case .media(let key, let down): keys.media(key, down: down)
        case .keyboardType(let iso): keys.setKeyboardType(iso: iso)
        case .text(let t): keys.typeText(t)
        default: break
        }
    }

    private func cursor() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }

    /// Relative pointer movement in global (top-left origin) display coordinates.
    private func movePointer(dx: Double, dy: Double, dragging: Bool) {
        let cur = cursor()
        lock.lock(); let rects = displays; let leftDown = leftHeld; lock.unlock()
        let p = DisplayGeometry.clamp((Double(cur.x) + dx, Double(cur.y) + dy), to: rects)
        let type: CGEventType = (dragging || leftDown) ? .leftMouseDragged : .mouseMoved
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: CGPoint(x: p.x, y: p.y), mouseButton: .left) else { return }
        e.flags.formUnion(keys.heldFlags)
        e.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx.rounded()))
        e.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy.rounded()))
        e.post(tap: .cghidEventTap)
    }

    private func button(_ b: MouseButton, down: Bool, count: Int) {
        let type: CGEventType, cgb: CGMouseButton
        switch (b, down) {
        case (.left, true): type = .leftMouseDown; cgb = .left
        case (.left, false): type = .leftMouseUp; cgb = .left
        case (.right, true): type = .rightMouseDown; cgb = .right
        case (.right, false): type = .rightMouseUp; cgb = .right
        }
        lock.lock(); if b == .left { leftHeld = down } else { rightHeld = down }; lock.unlock()
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: cursor(), mouseButton: cgb) else { return }
        e.flags.formUnion(keys.heldFlags)
        e.setIntegerValueField(.mouseEventClickState, value: Int64(count))
        e.post(tap: .cghidEventTap)
    }

    /// Pixel-precise continuous scroll with scroll/momentum phases (same shape as real trackpad events).
    private func scroll(dx: Double, dy: Double, scrollPhase: Int64, momentumPhase: Int64) {
        let natural = scrollDirection == 0 ? InputInjector.naturalScrolling : scrollDirection == 1
        let sign = natural ? 1.0 : -1.0
        lock.lock()
        if scrollPhase == 1 || momentumPhase == 1 { remX = 0; remY = 0 }
        scrollOpen = scrollPhase != 0 && scrollPhase != 4 ? true : (scrollPhase == 4 ? false : scrollOpen)
        momentumOpen = momentumPhase != 0 && momentumPhase != 3 ? true : (momentumPhase == 3 ? false : momentumOpen)
        let fx = dx * sign + remX, fy = dy * sign + remY
        let ix = fx.rounded(.towardZero), iy = fy.rounded(.towardZero)
        remX = fx - ix; remY = fy - iy
        lock.unlock()
        guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                              wheel1: Int32(iy), wheel2: Int32(ix), wheel3: 0) else { return }
        e.flags.formUnion(keys.heldFlags)
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: scrollPhase)
        e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentumPhase)
        e.post(tap: .cghidEventTap)
    }

    /// Release every button we hold and close any open scroll/momentum sequence.
    func releaseAll() {
        lock.lock()
        let l = leftHeld, r = rightHeld, s = scrollOpen, m = momentumOpen
        leftHeld = false; rightHeld = false; scrollOpen = false; momentumOpen = false
        lock.unlock()
        keys.releaseAll()
        if l, let e = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: cursor(), mouseButton: .left) { e.post(tap: .cghidEventTap) }
        if r, let e = CGEvent(mouseEventSource: source, mouseType: .rightMouseUp, mouseCursorPosition: cursor(), mouseButton: .right) { e.post(tap: .cghidEventTap) }
        if s { postPhase(scroll: 4, momentum: 0) }
        if m { postPhase(scroll: 0, momentum: 3) }
    }

    private func postPhase(scroll: Int64, momentum: Int64) {
        guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0) else { return }
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: scroll)
        e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        e.post(tap: .cghidEventTap)
    }

    // Debug hook for verifying shortcut synthesis.
    func debugShortcut(_ name: String) {
        let map: [String: SystemShortcuts.Action] = ["mission": .missionControl, "expose": .appExpose, "left": .spaceLeft, "right": .spaceRight]
        if let a = map[name] { SystemShortcuts.perform(a, source: source) }
    }
}
