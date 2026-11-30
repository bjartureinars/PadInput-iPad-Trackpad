import SwiftUI
import Observation
import PadInputKit

enum PadMode: String, CaseIterable, Identifiable {
    case trackpad, split
    var id: String { rawValue }
    var title: String { switch self { case .trackpad: "Trackpad"; case .split: "Split" } }
}

/// Persisted app settings (UserDefaults). Phase 5 extends this with speed/scroll tuning.
@Observable
final class Settings {
    var mode: PadMode { didSet { save() } }
    var legends: LegendSet { didSet { save() } }
    var physical: PhysicalLayout { didSet { save() } }
    var clickSound: Bool { didSet { save() } }
    /// Share of the screen height used by the keyboard in Split mode.
    var splitFraction: Double { didSet { save() } }
    var pointerSpeed: Double { didSet { save() } }
    var acceleration: Double { didSet { save() } }
    var scrollSpeed: Double { didSet { save() } }
    var scrollDirection: Int { didSet { save() } }     // 0 system, 1 natural, 2 traditional
    var swipes: Bool { didSet { save() } }
    var grabSound: Bool { didSet { save(); if grabSound { Sounds.shared.warmUp() } } }
    /// 0 soft, 1 click, 2 glass
    var soundStyle: Int { didSet { save(); Sounds.shared.style = Sounds.Style(rawValue: soundStyle) ?? .soft } }
    /// 0 automatic, 1 Icelandic, 2 English
    var dictationLanguage: Int { didSet { save() } }
    var dictationCode: String? { dictationLanguage == 1 ? "is" : dictationLanguage == 2 ? "en" : nil }
    var holdToGrab: Bool { didSet { save() } }
    var holdDelay: Double { didSet { save() } }
    var pressToGrab: Bool { didSet { save() } }
    var wifiEnabled: Bool { didSet { save() } }
    /// 0 = follow the iPad (default), 1 = light, 2 = dark.
    var appearance: Int { didSet { save() } }
    var colorScheme: ColorScheme? { appearance == 1 ? .light : appearance == 2 ? .dark : nil }

    var tuning: Tuning {
        var t = Tuning()
        t.pointerSpeed = Float(pointerSpeed); t.acceleration = Float(acceleration); t.scrollSpeed = Float(scrollSpeed)
        t.scrollDirection = UInt8(scrollDirection); t.swipes = swipes
        t.holdToGrab = holdToGrab; t.holdDelay = Float(holdDelay); t.pressToGrab = pressToGrab
        return t
    }

    init() {
        let d = UserDefaults.standard
        mode = PadMode(rawValue: d.string(forKey: "mode") ?? "") ?? .trackpad     // older "keyboard" setting maps to Trackpad (keyboard is one tap away)
        legends = LegendSet(rawValue: d.string(forKey: "legends") ?? "") ?? .icelandic
        physical = PhysicalLayout(rawValue: d.string(forKey: "physical") ?? "") ?? .iso
        clickSound = d.bool(forKey: "clickSound")
        let f = d.double(forKey: "splitFraction")
        pointerSpeed = (UserDefaults.standard.object(forKey: "pointerSpeed") as? Double) ?? 1.0
        acceleration = (UserDefaults.standard.object(forKey: "acceleration") as? Double) ?? 1.0
        scrollSpeed = (UserDefaults.standard.object(forKey: "scrollSpeed") as? Double) ?? 1.0
        scrollDirection = UserDefaults.standard.integer(forKey: "scrollDirection")
        swipes = (UserDefaults.standard.object(forKey: "swipes") as? Bool) ?? true
        grabSound = (UserDefaults.standard.object(forKey: "grabSound") as? Bool) ?? true
        soundStyle = UserDefaults.standard.integer(forKey: "soundStyle")
        dictationLanguage = UserDefaults.standard.integer(forKey: "dictationLanguage")
        holdToGrab = (UserDefaults.standard.object(forKey: "holdToGrab") as? Bool) ?? true
        holdDelay = (UserDefaults.standard.object(forKey: "holdDelay") as? Double) ?? 0.45
        pressToGrab = UserDefaults.standard.bool(forKey: "pressToGrab")
        wifiEnabled = UserDefaults.standard.bool(forKey: "wifiEnabled")
        appearance = UserDefaults.standard.integer(forKey: "appearance")
        splitFraction = f == 0 ? 0.58 : min(max(f, 0.3), 0.8)
        Sounds.shared.style = Sounds.Style(rawValue: soundStyle) ?? .soft
    }

    private func save() {
        let d = UserDefaults.standard
        d.set(mode.rawValue, forKey: "mode"); d.set(legends.rawValue, forKey: "legends")
        d.set(physical.rawValue, forKey: "physical"); d.set(clickSound, forKey: "clickSound"); d.set(splitFraction, forKey: "splitFraction")
        d.set(pointerSpeed, forKey: "pointerSpeed"); d.set(acceleration, forKey: "acceleration"); d.set(scrollSpeed, forKey: "scrollSpeed")
        d.set(scrollDirection, forKey: "scrollDirection"); d.set(swipes, forKey: "swipes"); d.set(grabSound, forKey: "grabSound"); d.set(dictationLanguage, forKey: "dictationLanguage"); d.set(soundStyle, forKey: "soundStyle"); d.set(holdToGrab, forKey: "holdToGrab"); d.set(holdDelay, forKey: "holdDelay"); d.set(pressToGrab, forKey: "pressToGrab")
        d.set(wifiEnabled, forKey: "wifiEnabled"); d.set(appearance, forKey: "appearance")
    }
}
