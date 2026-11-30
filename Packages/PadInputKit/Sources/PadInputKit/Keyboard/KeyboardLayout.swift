import Foundation

public enum PhysicalLayout: String, Codable, CaseIterable, Sendable { case ansi, iso }
public enum LegendSet: String, Codable, CaseIterable, Sendable { case us, icelandic
    var tableKey: String { self == .us ? "us" : "is" }
}

public enum KeyKind: Equatable, Sendable { case normal, modifier, capsLock }
public enum FnRowAction: Equatable, Sendable { case media(UInt8), key(UInt16) }

public struct KeySpec: Equatable, Sendable {
    public var code: UInt16
    /// Geometry in key units (1.0 = standard key width/height); the view insets for gaps.
    public var x: Double, y: Double, w: Double, h: Double
    public var kind: KeyKind = .normal
    /// Fixed legend for non-character keys ("esc", "return"...). Character keys take theirs from `Legends`.
    public var label: String?
    public var symbol: String?          // SF Symbol shown instead of text
    public var fnRow: FnRowAction?      // default (media) action of a function-row key; plain F-key while fn is active
    public var isCharacter: Bool { label == nil && symbol == nil }
    public var id: String { "\(code)@\(x),\(y)" }
}

/// What a key press sends.
public enum KeyOutput: Equatable, Sendable { case key(UInt16), media(UInt8) }

public struct KeyboardGeometry: Sendable {
    public var layout: PhysicalLayout
    public var keys: [KeySpec]
    public static let width = 15.0
    public static let height = 5.72
}

public enum KeyboardLayout {
    // macOS virtual keycodes
    public enum Code {
        public static let esc: UInt16 = 53, tab: UInt16 = 48, caps: UInt16 = 57, ret: UInt16 = 36, delete: UInt16 = 51, space: UInt16 = 49
        public static let lShift: UInt16 = 56, rShift: UInt16 = 60, lCtrl: UInt16 = 59, rCtrl: UInt16 = 62
        public static let lOpt: UInt16 = 58, rOpt: UInt16 = 61, lCmd: UInt16 = 55, rCmd: UInt16 = 54, fn: UInt16 = 63
        public static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
        public static let ansiGrave: UInt16 = 50, isoSection: UInt16 = 10, backslash: UInt16 = 42
        public static let modifiers: Set<UInt16> = [56, 60, 59, 62, 58, 61, 55, 54, 63]
    }

    private static let numberRow: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24]
    private static let qwertyRow: [UInt16] = [12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30]
    private static let homeRow: [UInt16] = [0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39]
    private static let bottomRow: [UInt16] = [6, 7, 8, 9, 11, 45, 46, 43, 47, 44]

    private static let fKeys: [(UInt16, FnRowAction, String)] = [
        (122, .media(3), "sun.min.fill"), (120, .media(2), "sun.max.fill"),
        (99, .key(160), "rectangle.3.group"), (118, .key(131), "square.grid.3x3.fill"),
        (96, .media(22), "light.min"), (97, .media(21), "light.max"),
        (98, .media(18), "backward.fill"), (100, .media(16), "playpause.fill"), (101, .media(17), "forward.fill"),
        (109, .media(7), "speaker.slash.fill"), (103, .media(1), "speaker.wave.1.fill"), (111, .media(0), "speaker.wave.3.fill"),
    ]

    public static func make(_ layout: PhysicalLayout) -> KeyboardGeometry {
        var keys = [KeySpec]()
        func add(_ code: UInt16, _ x: Double, _ y: Double, _ w: Double, _ h: Double = 1, kind: KeyKind = .normal,
                 label: String? = nil, symbol: String? = nil, fnRow: FnRowAction? = nil) {
            keys.append(KeySpec(code: code, x: x, y: y, w: w, h: h, kind: kind, label: label, symbol: symbol, fnRow: fnRow))
        }
        let iso = layout == .iso

        // Function row
        add(Code.esc, 0, 0, 1.5, 0.72, label: "esc")
        for (i, f) in fKeys.enumerated() { add(f.0, 1.5 + Double(i) * 1.125, 0, 1.125, 0.72, label: "F\(i + 1)", symbol: f.2, fnRow: f.1) }

        // Number row
        var x = 0.0
        add(iso ? Code.isoSection : Code.ansiGrave, x, 0.72, 1); x += 1
        for c in numberRow { add(c, x, 0.72, 1); x += 1 }
        add(Code.delete, x, 0.72, 2, label: "delete")

        // QWERTY row
        add(Code.tab, 0, 1.72, 1.5, label: "tab"); x = 1.5
        for (i, c) in qwertyRow.enumerated() {
            let w = (iso && i == qwertyRow.count - 1) ? 1.25 : 1
            add(c, x, 1.72, w); x += w
        }
        if iso { add(Code.ret, 13.75, 1.72, 1.25, 2, label: "return") } else { add(Code.backslash, x, 1.72, 1.5) }

        // Home row
        add(Code.caps, 0, 2.72, 1.75, kind: .capsLock, label: "caps lock"); x = 1.75
        for c in homeRow { add(c, x, 2.72, 1); x += 1 }
        if iso { add(Code.backslash, x, 2.72, 1) } else { add(Code.ret, x, 2.72, 2.25, label: "return") }

        // Bottom letter row
        if iso {
            add(Code.lShift, 0, 3.72, 1.25, kind: .modifier, label: "shift")
            add(Code.ansiGrave, 1.25, 3.72, 1)           // the extra ISO key (keycode 50 on ISO keyboards)
            x = 2.25
        } else {
            add(Code.lShift, 0, 3.72, 2.25, kind: .modifier, label: "shift"); x = 2.25
        }
        for c in bottomRow { add(c, x, 3.72, 1); x += 1 }
        add(Code.rShift, x, 3.72, KeyboardGeometry.width - x, kind: .modifier, label: "shift")

        // Space row
        let y = 4.72
        add(Code.fn, 0, y, 1, kind: .modifier, label: "fn", symbol: "globe")
        add(Code.lCtrl, 1, y, 1, kind: .modifier, label: "control")
        add(Code.lOpt, 2, y, 1, kind: .modifier, label: "option")
        add(Code.lCmd, 3, y, 1.25, kind: .modifier, label: "command")
        add(Code.space, 4.25, y, 5.5, label: " ")
        add(Code.rCmd, 9.75, y, 1.25, kind: .modifier, label: "command")
        add(Code.rOpt, 11, y, 1, kind: .modifier, label: "option")
        add(Code.left, 12, y, 1, symbol: "arrowtriangle.left.fill")
        add(Code.up, 13, y, 1, 0.5, symbol: "arrowtriangle.up.fill")
        add(Code.down, 13, y + 0.5, 1, 0.5, symbol: "arrowtriangle.down.fill")
        add(Code.right, 14, y, 1, symbol: "arrowtriangle.right.fill")
        return KeyboardGeometry(layout: layout, keys: keys)
    }

    /// What pressing `key` sends. Function-row keys act as media keys unless fn is active.
    public static func output(for key: KeySpec, fnActive: Bool) -> KeyOutput {
        if !fnActive, let a = key.fnRow {
            switch a { case .media(let k): return .media(k); case .key(let c): return .key(c) }
        }
        return .key(key.code)
    }

    /// [unshifted, shifted] legend for a character key, from the real macOS layout tables.
    public static func legend(code: UInt16, set: LegendSet, physical: PhysicalLayout) -> (main: String, shifted: String)? {
        guard let l = GeneratedLegends.table["\(set.tableKey)-\(physical.rawValue)"]?[code], l.count == 2 else { return nil }
        return (l[0], l[1])
    }
}
