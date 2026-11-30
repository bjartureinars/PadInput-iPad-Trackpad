import SwiftUI
import UIKit

/// One place for every colour, metric and animation, so the whole app feels consistent.
///
/// Rules this follows (Apple HIG, via the apple-design skill):
/// - Colours are semantic and adapt to the system's light/dark appearance and Increase Contrast; there is no
///   app-specific appearance switch (`dark-mode.md › Best practices`).
/// - Legend text meets 4.5:1 against its key (`accessibility.md › Vision`); body type never goes below 11 pt.
/// - Liquid Glass only on the floating control layer, never on the content (keys, trackpad) (`liquid-glass.md`).
/// - Motion is brief, cancellable, and off the critical path: pressing is instant, only the release eases back;
///   every animation has a Reduce Motion branch (`motion.md`).
enum DS {
    enum Palette {
        /// Flat bodies: silver aluminium in light, space grey in dark. No gradients. Never pure black behind glass.
        static let board = dyn(light: 0xCBCCD1, dark: 0x1B1B1E)
        static let trackpad = dyn(light: 0xE6E7EB, dark: 0x2A2A2E)
        static let trackpadEdge = dyn(light: 0xB5B6BC, dark: 0x3F3F44)

        // Keycaps (all keys share one face, like a real Mac keyboard)
        static let keyFace = dyn(light: 0xFBFBFC, dark: 0x38383C)
        static let keyPressed = dyn(light: 0xD6D7DC, dark: 0x5B5B61)
        static let keyEdge = dyn(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.30, darkAlpha: 0.10,
                                 highLightAlpha: 0.65, highDarkAlpha: 0.35)
        static let keyShadow = dyn(light: 0x000000, dark: 0x000000)

        // Legends: contrast on the key face — light 8.1:1 / 5.2:1, dark 12.4:1 / 5.5:1
        static let legend = dyn(light: 0x3C3C41, dark: 0xF2F2F7)
        static let legendDim = dyn(light: 0x66666B, dark: 0xB0B0B5, highLight: 0x3C3C41, highDark: 0xF2F2F7)
        static let onAccent = UIColor.white
        static let accent = UIColor.systemBlue
        static let led = UIColor.systemGreen
    }

    enum Metric {
        /// Space between keycaps (total, i.e. each key is inset by half of this).
        static let keyGap: CGFloat = 6
        /// Corner radius as a share of the key's short side (a Magic Keyboard is ~12%; this sits just under it).
        static let cornerFraction: CGFloat = 0.11
        static let pressedScale: CGFloat = 0.97
        /// Keys are nearly square, like the real thing.
        static let keyAspectCap: CGFloat = 1.06
    }

    enum Motion {
        static var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }
        /// Key release: fast ease-out, no bounce (a tap has no momentum to earn overshoot).
        static let releaseDuration: TimeInterval = 0.14
        static let releaseCurve = CAMediaTimingFunction(controlPoints: 0.2, 0.0, 0.0, 1.0)
        /// Tap-driven SwiftUI transitions: critically damped.
        static let tap = Animation.smooth(duration: 0.30)
        /// A large surface opening or closing from a button: tap-driven, so critically damped (no bounce).
        static let panel = Animation.smooth(duration: 0.42)
        /// Content inside the surface arrives a beat later and quicker.
        static let content = Animation.easeOut(duration: 0.22).delay(0.08)
        /// Small, brisk feedback (button press).
        static let snap = Animation.snappy(duration: 0.22)
        /// Reduce Motion substitute: a short crossfade, never nothing.
        static let reduced = Animation.easeOut(duration: 0.12)
        static func animation(_ a: Animation) -> Animation { reduceMotion ? reduced : a }
    }

    private static func dyn(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1,
                            highLight: UInt32? = nil, highDark: UInt32? = nil,
                            highLightAlpha: CGFloat? = nil, highDarkAlpha: CGFloat? = nil) -> UIColor {
        UIColor { t in
            let isDark = t.userInterfaceStyle == .dark, high = t.accessibilityContrast == .high
            if isDark { return UIColor(hex: high ? (highDark ?? dark) : dark, alpha: high ? (highDarkAlpha ?? darkAlpha) : darkAlpha) }
            return UIColor(hex: high ? (highLight ?? light) : light, alpha: high ? (highLightAlpha ?? lightAlpha) : lightAlpha)
        }
    }
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

extension Color {
    static let dsBoard = Color(DS.Palette.board)
    static let dsAccent = Color(DS.Palette.accent)
    static let dsTrackpad = Color(DS.Palette.trackpad)
    static let dsTrackpadEdge = Color(DS.Palette.trackpadEdge)
}
