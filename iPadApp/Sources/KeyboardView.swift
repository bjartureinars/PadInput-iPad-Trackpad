import SwiftUI
import UIKit
import PadInputKit

/// The whole keyboard is ONE multitouch UIView: keys fire on touch-down, every finger is independent (rollover),
/// visual feedback is a layer change applied synchronously in the touch handler (no animation on press-down).
final class KeyboardView: UIView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
    var send: ((Message) -> Void)?
    var clickSound = false
    /// Max key height / width. Near-square in Split; taller when the keyboard owns the whole display.
    var aspectCap: CGFloat = DS.Metric.keyAspectCap { didSet { if oldValue != aspectCap { setNeedsLayout() } } }

    private final class Item {
        let spec: KeySpec
        let box = CALayer()                          // carries the shadow and the press transform
        let face = CALayer()                         // the flat keycap, with a thin edge
        let main = CATextLayer(), top = CATextLayer(), fnText = CATextLayer(), glyph = CATextLayer()
        let icon = CALayer()
        var iconPt: CGFloat = 0
        var compactFn = false
        let led = CALayer()
        var touches = 0
        var frame = CGRect.zero
        init(_ s: KeySpec) { spec = s }
    }
    private var items = [Item]()
    private var machine = ModifierMachine()
    private var touchItem: [ObjectIdentifier: Int] = [:]
    private var touchOutput: [ObjectIdentifier: KeyOutput] = [:]
    private var legendSet = LegendSet.icelandic
    private var physical = PhysicalLayout.iso
    private var built = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isAccessibilityElement = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (self: KeyboardView, _) in self.applyTheme() }
        applyTheme()
        NotificationCenter.default.addObserver(self, selector: #selector(inactive), name: UIApplication.willResignActiveNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // Keep the system's three-finger undo/redo/copy/paste gestures away from this view.
    override var undoManager: UndoManager? { nil }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { false }

    @objc private func inactive() { releaseAll(send: true) }
    override func didMoveToWindow() { if window == nil { releaseAll(send: true) } }

    // MARK: Configuration

    func configure(legends: LegendSet, physical: PhysicalLayout) {
        if built && legends == legendSet && physical == self.physical { return }
        releaseAll(send: true)
        legendSet = legends; self.physical = physical; built = true
        rebuild()
    }

    /// Hidden or covered: release every key and modifier so nothing stays down on the Mac.
    func deactivate() { releaseAll(send: true) }

    /// The Mac released everything (reconnect): forget local state without sending.
    func resetLocalState() { releaseAll(send: false) }

    private static let modGlyph = ["shift": "⇧", "control": "⌃", "option": "⌥", "command": "⌘"]

    private func rebuild() {
        items.forEach { $0.box.removeFromSuperlayer() }
        let scale = traitCollection.displayScale
        items = KeyboardLayout.make(physical).keys.map { spec in
            let it = Item(spec)
            for t in [it.main, it.top, it.fnText, it.glyph] {
                t.contentsScale = scale; t.truncationMode = .none; t.alignmentMode = .center
            }
            it.icon.contentsScale = scale; it.icon.contentsGravity = .center
            it.face.masksToBounds = true
            it.face.borderWidth = 1 / scale
            it.led.isHidden = true
            it.box.shadowOffset = CGSize(width: 0, height: 1); it.box.shadowRadius = 1
            it.box.addSublayer(it.face)
            [it.top, it.main, it.glyph, it.icon, it.fnText, it.led].forEach { it.face.addSublayer($0) }
            layer.addSublayer(it.box)
            fill(it)
            return it
        }
        setNeedsLayout()
        applyTheme()
        rebuildAccessibility()
    }

    /// Resolve the dynamic colours for the current appearance / contrast and repaint.
    private func applyTheme() {
        backgroundColor = DS.Palette.board.resolvedColor(with: traitCollection)
        for it in items { renderIcon(it) }
        refreshAll(animated: false)
    }

    /// Re-draw a key's SF Symbol at its current size and tint (sizes follow the key, so icons scale with the keyboard).
    private func renderIcon(_ it: Item) {
        guard it.iconPt > 0 else { return }
        it.icon.contents = Self.symbolImage(it.spec, pointSize: it.iconPt, scale: traitCollection.displayScale,
                                            tint: DS.Palette.legend.resolvedColor(with: traitCollection))
    }

    private static func symbolImage(_ s: KeySpec, pointSize: CGFloat, scale: CGFloat, tint: UIColor) -> CGImage? {
        guard let sym = s.symbol else { return nil }
        let cfg = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        guard let img = UIImage(systemName: sym, withConfiguration: cfg) else { return nil }
        let t = img.withTintColor(tint, renderingMode: .alwaysOriginal)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = scale
        return UIGraphicsImageRenderer(size: img.size, format: fmt).image { _ in t.draw(at: .zero) }.cgImage
    }

    private func fill(_ it: Item) {
        let s = it.spec
        it.main.string = nil; it.top.string = nil; it.fnText.string = nil; it.glyph.string = nil
        if s.isCharacter {
            if s.code == KeyboardLayout.Code.space { return }
            if let l = KeyboardLayout.legend(code: s.code, set: legendSet, physical: physical) {
                if l.shifted == l.main.uppercased() && l.main.lowercased() != l.main.uppercased() { it.main.string = l.shifted }   // letters
                else { it.top.string = l.shifted; it.main.string = l.main }
            }
        } else if let label = s.label, s.fnRow == nil || s.symbol == nil {
            it.main.string = s.code == KeyboardLayout.Code.fn ? nil : label
            if let g = Self.modGlyph[label] { it.glyph.string = g }
        }
        if s.symbol != nil, s.fnRow != nil { it.fnText.string = s.label }
        if s.code == KeyboardLayout.Code.fn { it.glyph.string = "fn" }
    }

    // MARK: Layout

    private let sideMargin: CGFloat = 10, topInset: CGFloat = 58, bottomMargin: CGFloat = 8

    /// Mac-style label alignment: edge keys put their word in a corner, everything else is centred.
    private func alignment(_ s: KeySpec) -> CATextLayerAlignmentMode {
        guard !s.isCharacter, s.symbol == nil || s.fnRow != nil else { return .center }
        switch s.label {
        case "tab", "caps lock": return .left
        case "delete", "return": return .right
        case "shift", "fn": return s.x < 7 ? .left : .right
        default: return .center
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let boardW = bounds.width - 2 * sideMargin
        let sx = boardW / CGFloat(KeyboardGeometry.width)
        let availH = bounds.height - topInset - bottomMargin
        let sy = min(availH / CGFloat(KeyboardGeometry.height), sx * aspectCap)
        let originY = topInset + availH - sy * CGFloat(KeyboardGeometry.height)     // bottom-aligned like a real keyboard
        for it in items {
            let s = it.spec
            it.frame = CGRect(x: sideMargin + CGFloat(s.x) * sx, y: originY + CGFloat(s.y) * sy, width: CGFloat(s.w) * sx, height: CGFloat(s.h) * sy)
            let r = it.frame.insetBy(dx: DS.Metric.keyGap / 2, dy: DS.Metric.keyGap / 2)
            let radius = min(r.width, r.height) * DS.Metric.cornerFraction
            it.box.transform = CATransform3DIdentity
            it.box.frame = r
            it.face.frame = it.box.bounds
            it.face.cornerRadius = radius
            it.box.shadowPath = UIBezierPath(roundedRect: it.box.bounds, cornerRadius: radius).cgPath
            let b = it.face.bounds

            let words = !s.isCharacter && (s.symbol == nil || s.fnRow != nil) && s.fnRow == nil
            let h = b.height
            let charSize = max(12, min(h * 0.32, 24))
            let wordSize = max(10, min(h * 0.20, 13))
            let pad: CGFloat = max(5, min(h * 0.10, 9))
            let align = alignment(s)
            // Small (compressed) keys drop secondary detail instead of letting it collide or scale oddly.
            let showTop = h >= 42
            let showGlyph = h >= 46
            let compactFn = it.spec.fnRow != nil && h < 40
            it.compactFn = compactFn
            it.top.isHidden = !showTop
            it.glyph.isHidden = !showGlyph
            it.main.alignmentMode = align; it.glyph.alignmentMode = align
            it.main.fontSize = words ? wordSize : charSize
            it.main.font = UIFont.systemFont(ofSize: words ? wordSize : charSize, weight: words ? .regular : .medium)
            let topSize = max(10, charSize * 0.62)
            it.top.fontSize = topSize; it.top.font = UIFont.systemFont(ofSize: topSize, weight: .regular)
            it.fnText.fontSize = 10; it.fnText.font = UIFont.systemFont(ofSize: 10, weight: .regular)
            it.glyph.fontSize = wordSize + 3; it.glyph.font = UIFont.systemFont(ofSize: wordSize + 3, weight: .regular)

            if it.top.string != nil && showTop {                  // number row etc.: shifted legend above, main below
                it.top.frame = CGRect(x: 0, y: h * 0.12, width: b.width, height: topSize + 4)
                it.main.frame = CGRect(x: 0, y: h * 0.42, width: b.width, height: charSize + 4)
            } else if words {
                let wx = align == .center ? 0 : pad, ww = b.width - (align == .center ? 0 : 2 * pad)
                if showGlyph {
                    it.main.frame = CGRect(x: wx, y: max(2, h - wordSize - pad - 3), width: ww, height: wordSize + 4)
                    it.glyph.frame = CGRect(x: wx, y: max(2, pad - 2), width: ww, height: wordSize + 7)
                } else {
                    it.main.frame = CGRect(x: wx, y: max(1, (h - wordSize - 4) / 2), width: ww, height: wordSize + 4)
                }
            } else {
                it.main.frame = CGRect(x: 0, y: (h - charSize - 4) / 2, width: b.width, height: charSize + 6)
            }

            // Icons: sized from the key, re-rendered when the size changes; arrows centred, globe bottom-left.
            let isFnKey = s.code == KeyboardLayout.Code.fn
            let isArrow = (123...126).contains(s.code)
            var iconPt: CGFloat = 0
            if s.fnRow != nil { iconPt = max(9, min(h * (compactFn ? 0.42 : 0.34), 17)) }
            else if isFnKey { iconPt = max(10, min(h * 0.26, 16)) }
            else if s.symbol != nil { iconPt = max(8, min(h * (isArrow && s.h < 1 ? 0.40 : 0.24), 15)) }
            if abs(iconPt - it.iconPt) > 0.5 { it.iconPt = iconPt; renderIcon(it) }
            if s.fnRow != nil {
                it.icon.contentsGravity = .center
                it.icon.frame = compactFn ? b : CGRect(x: 0, y: h * 0.10, width: b.width, height: h * 0.44)
            } else if isFnKey {
                it.icon.contentsGravity = .resizeAspect               // exact frame: globe sits in the bottom-left corner
                let g = iconPt * 1.15
                it.icon.frame = CGRect(x: pad, y: h - pad - g, width: g, height: g)
            } else {
                it.icon.contentsGravity = .center
                it.icon.frame = b                                     // arrows sit at the exact centre of their keys
            }
            it.fnText.frame = CGRect(x: 0, y: h * 0.60, width: b.width, height: 13)
            it.led.frame = CGRect(x: pad, y: pad, width: 6, height: 6); it.led.cornerRadius = 3
        }
        CATransaction.commit()
        refreshAll(animated: false)
        rebuildAccessibility()
    }

    // MARK: Visual state

    private func modState(_ it: Item) -> ModState { it.spec.kind == .normal ? .up : machine.state(it.spec.code) }

    private func refresh(_ it: Item, animated: Bool) {
        let tc = traitCollection
        let pressed = it.touches > 0
        let state = modState(it)
        let isCaps = it.spec.code == KeyboardLayout.Code.caps
        var face = DS.Palette.keyFace, legend = DS.Palette.legend, dim = DS.Palette.legendDim
        var edge = DS.Palette.keyEdge, edgeWidth: CGFloat = 1 / tc.displayScale
        if state == .locked && !isCaps { face = DS.Palette.accent; legend = DS.Palette.onAccent; dim = DS.Palette.onAccent }
        if state == .oneShot { edge = DS.Palette.accent; edgeWidth = 2; legend = DS.Palette.accent }
        if pressed { face = DS.Palette.keyPressed }

        let t: CATransform3D = pressed ? CATransform3DMakeScale(DS.Metric.pressedScale, DS.Metric.pressedScale, 1) : CATransform3DIdentity
        CATransaction.begin()
        // Pressing is instant (feedback on touch-down); only the release eases back.
        if animated && !pressed && !DS.Motion.reduceMotion {
            CATransaction.setAnimationDuration(DS.Motion.releaseDuration)
            CATransaction.setAnimationTimingFunction(DS.Motion.releaseCurve)
        } else { CATransaction.setDisableActions(true) }
        it.face.backgroundColor = face.resolvedColor(with: tc).cgColor
        it.face.borderColor = edge.resolvedColor(with: tc).cgColor
        it.face.borderWidth = edgeWidth
        it.box.shadowColor = DS.Palette.keyShadow.resolvedColor(with: tc).cgColor
        it.box.shadowOpacity = tc.userInterfaceStyle == .dark ? 0.55 : 0.16
        it.box.transform = t
        let l = legend.resolvedColor(with: tc).cgColor
        it.main.foregroundColor = l; it.glyph.foregroundColor = l
        it.top.foregroundColor = dim.resolvedColor(with: tc).cgColor
        it.fnText.foregroundColor = dim.resolvedColor(with: tc).cgColor
        it.led.backgroundColor = DS.Palette.led.resolvedColor(with: tc).cgColor
        it.led.isHidden = !(isCaps && machine.state(it.spec.code) == .locked)
        if it.spec.fnRow != nil {
            let fn = machine.isActive(KeyboardLayout.Code.fn)
            it.icon.isHidden = fn; it.fnText.isHidden = fn || it.compactFn
            it.main.string = fn ? it.spec.label : nil
        }
        CATransaction.commit()
    }

    // MARK: VoiceOver — every key is an element; double-tap types it.

    private final class KeyElement: UIAccessibilityElement {
        var onActivate: (() -> Bool)?
        var valueProvider: (() -> String?)?
        override func accessibilityActivate() -> Bool { onActivate?() ?? false }
        override var accessibilityValue: String? { get { valueProvider?() } set {} }
    }

    private static let fnNames: [UInt16: String] = [
        122: "Brightness Down", 120: "Brightness Up", 99: "Mission Control", 118: "Launchpad",
        96: "Keyboard Backlight Down", 97: "Keyboard Backlight Up", 98: "Previous Track", 100: "Play or Pause",
        101: "Next Track", 109: "Mute", 103: "Volume Down", 111: "Volume Up",
        123: "Left Arrow", 124: "Right Arrow", 125: "Down Arrow", 126: "Up Arrow", 49: "Space", 63: "Function",
    ]

    private func spokenName(_ s: KeySpec) -> String {
        if let n = Self.fnNames[s.code] { return n }
        if let l = s.label, !s.isCharacter { return l.capitalized }
        if let l = KeyboardLayout.legend(code: s.code, set: legendSet, physical: physical) { return l.main }
        return "Key"
    }

    private func rebuildAccessibility() {
        accessibilityElements = items.enumerated().map { i, it in
            let e = KeyElement(accessibilityContainer: self)
            e.accessibilityLabel = spokenName(it.spec)
            e.accessibilityTraits = .keyboardKey
            e.accessibilityFrameInContainerSpace = it.frame
            e.onActivate = { [weak self] in self?.activate(i); return true }
            e.valueProvider = { [weak self] in
                guard it.spec.kind != .normal, let st = self?.machine.state(it.spec.code) else { return nil }
                switch st { case .locked: return "Locked"; case .oneShot: return "On for next key"; case .held: return "Held"; case .up: return nil }
            }
            return e
        }
    }

    private func activate(_ i: Int) {
        let id = ObjectIdentifier(items[i]); touchItem[id] = i; press(i, id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in self?.release(id) }
    }

    private func refreshAll(animated: Bool = true) { items.forEach { refresh($0, animated: animated) } }

    // MARK: Touch handling

    private func hit(_ p: CGPoint) -> Int? {
        var best: (Int, CGFloat)?
        for (i, it) in items.enumerated() {
            if it.frame.contains(p) { return i }
            let dx = max(it.frame.minX - p.x, 0, p.x - it.frame.maxX), dy = max(it.frame.minY - p.y, 0, p.y - it.frame.maxY)
            let d = hypot(dx, dy)
            if d < 14, best == nil || d < best!.1 { best = (i, d) }
        }
        return best?.0
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            guard let i = hit(t.location(in: self)) else { continue }
            touchItem[ObjectIdentifier(t)] = i
            press(i, ObjectIdentifier(t))
        }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { for t in touches { release(ObjectIdentifier(t)) } }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { for t in touches { release(ObjectIdentifier(t)) } }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    private func emit(_ outs: [ModOutput]) {
        for o in outs {
            switch o {
            case .down(let c): send?(.key(code: c, down: true))
            case .up(let c): send?(.key(code: c, down: false))
            }
        }
    }

    private func press(_ i: Int, _ id: ObjectIdentifier) {
        let it = items[i]
        it.touches += 1
        if it.spec.kind != .normal {
            emit(machine.modDown(it.spec.code, now: now))
            refreshAll(animated: false)
        } else {
            machine.normalKeyDown()
            let out = KeyboardLayout.output(for: it.spec, fnActive: machine.isActive(KeyboardLayout.Code.fn))
            touchOutput[id] = out
            switch out {
            case .key(let c): send?(.key(code: c, down: true))
            case .media(let k): send?(.media(key: k, down: true))
            }
            refresh(it, animated: false)
        }
        if clickSound { Sounds.shared.play(.key) }
    }

    private func release(_ id: ObjectIdentifier) {
        guard let i = touchItem.removeValue(forKey: id) else { return }
        let it = items[i]
        it.touches = max(0, it.touches - 1)
        if it.spec.kind != .normal {
            emit(machine.modUp(it.spec.code, now: now))
        } else {
            if let out = touchOutput.removeValue(forKey: id) {
                switch out {
                case .key(let c): send?(.key(code: c, down: false))
                case .media(let k): send?(.media(key: k, down: false))
                }
            }
            emit(machine.normalKeyUp())
        }
        refreshAll(animated: true)
    }

    /// Release every key and modifier (view going away, app inactive, mode change).
    private func releaseAll(send doSend: Bool) {
        if doSend {
            for (_, out) in touchOutput {
                switch out {
                case .key(let c): send?(.key(code: c, down: false))
                case .media(let k): send?(.media(key: k, down: false))
                }
            }
            emit(machine.releaseAll())
        } else { _ = machine.releaseAll() }
        touchOutput.removeAll(); touchItem.removeAll()
        items.forEach { $0.touches = 0 }
        refreshAll(animated: false)
    }
}

struct KeyboardSurface: UIViewRepresentable {
    let settings: Settings
    let generation: Int
    var active = true
    var aspectCap: CGFloat = DS.Metric.keyAspectCap
    let send: (Message) -> Void

    final class Coordinator { var generation = -1 }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> KeyboardView {
        let v = KeyboardView()
        v.send = send
        return v
    }
    func updateUIView(_ v: KeyboardView, context: Context) {
        v.send = send
        v.clickSound = settings.clickSound
        v.aspectCap = aspectCap
        if !active { v.deactivate() }
        if context.coordinator.generation != generation {
            if context.coordinator.generation != -1 { v.resetLocalState() }
            context.coordinator.generation = generation
        }
        v.configure(legends: settings.legends, physical: settings.physical)
    }
    static func dismantleUIView(_ v: KeyboardView, coordinator: Coordinator) { v.didMoveToWindow(); v.removeFromSuperview() }
}
