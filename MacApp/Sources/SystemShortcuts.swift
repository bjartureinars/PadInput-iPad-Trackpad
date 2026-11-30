import Foundation
import CoreGraphics

/// Mission Control / App Exposé / Spaces via synthesized keyboard shortcuts (public API only).
/// Requires the matching shortcuts to be enabled in System Settings → Keyboard → Keyboard Shortcuts → Mission Control.
/// If a macOS version stops honouring these, a private-API fallback would live in THIS file only.
enum SystemShortcuts {
    enum Action { case missionControl, appExpose, spaceLeft, spaceRight }

    private static let arrow: [Action: CGKeyCode] = [.missionControl: 126, .appExpose: 125, .spaceLeft: 123, .spaceRight: 124]

    static func perform(_ a: Action, source: CGEventSource?) {
        guard let code = arrow[a] else { return }
        let flags: CGEventFlags = [.maskControl, .maskSecondaryFn]      // arrows carry the fn flag
        let ctrl = CGEvent(keyboardEventSource: source, virtualKey: 59, keyDown: true)   // left control
        ctrl?.flags = .maskControl
        ctrl?.post(tap: .cghidEventTap)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
        }
        let up = CGEvent(keyboardEventSource: source, virtualKey: 59, keyDown: false)
        up?.flags = []
        up?.post(tap: .cghidEventTap)
    }
}
