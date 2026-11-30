import SwiftUI
import UIKit
import PadInputKit

/// Full-screen multitouch surface. Sends raw touch samples (including coalesced) and nothing else;
/// all gesture interpretation happens on the Mac.
final class TouchSurfaceView: UIView {
    var onSamples: (([TouchSample]) -> Void)?
    var onLayout: ((CGSize) -> Void)?
    var clickSound = false
    private let ring = CAShapeLayer()
    private var lastPoint = CGPoint.zero
    private var ringOn = false
    private var ids: [ObjectIdentifier: UInt8] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        ring.path = UIBezierPath(ovalIn: CGRect(x: -34, y: -34, width: 68, height: 68)).cgPath
        ring.fillColor = DS.Palette.accent.withAlphaComponent(0.14).cgColor
        ring.strokeColor = DS.Palette.accent.cgColor
        ring.lineWidth = 3
        ring.opacity = 0
        layer.addSublayer(ring)
    }

    /// Cue for a grabbed drag: a ring under the finger (instant on, quick fade off) plus the system click.
    func setGrabbed(_ on: Bool) {
        guard on != ringOn else { return }
        ringOn = on
        CATransaction.begin()
        if on {
            CATransaction.setDisableActions(true)
            ring.position = lastPoint; ring.opacity = 1
            if !DS.Motion.reduceMotion {
                let a = CABasicAnimation(keyPath: "transform.scale"); a.fromValue = 0.6; a.toValue = 1.0
                a.duration = 0.16; a.timingFunction = DS.Motion.releaseCurve
                ring.add(a, forKey: "pop")
            }
            if clickSound { Sounds.shared.play(.grab) }
        } else {
            CATransaction.setAnimationDuration(0.15)
            ring.opacity = 0
            if clickSound { Sounds.shared.play(.drop) }
        }
        CATransaction.commit()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var undoManager: UndoManager? { nil }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { false }

    override func layoutSubviews() { super.layoutSubviews(); onLayout?(bounds.size) }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { emit(touches, event, .began) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { emit(touches, event, .moved) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { emit(touches, event, .ended) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { emit(touches, event, .cancelled) }

    private func emit(_ touches: Set<UITouch>, _ event: UIEvent?, _ phase: TouchPhase) {
        var out = [TouchSample]()
        for t in touches {
            let key = ObjectIdentifier(t)
            let id: UInt8
            if phase == .began {
                var n: UInt8 = 0
                let used = Set(ids.values)
                while used.contains(n) { n += 1 }
                id = n; ids[key] = n
            } else if let i = ids[key] { id = i } else { continue }

            if phase == .moved, let co = event?.coalescedTouches(for: t), !co.isEmpty {
                for c in co { out.append(sample(c, id, .moved)) }
            } else {
                out.append(sample(t, id, phase))
            }
            if phase == .ended || phase == .cancelled { ids[key] = nil }
        }
        guard !out.isEmpty else { return }
        let max = WireConstants.maxTouchesPerFrame
        var i = 0
        while i < out.count { onSamples?(Array(out[i..<min(i + max, out.count)])); i += max }
    }

    private func sample(_ t: UITouch, _ id: UInt8, _ phase: TouchPhase) -> TouchSample {
        let p = t.location(in: self)
        lastPoint = p
        if ringOn { CATransaction.begin(); CATransaction.setDisableActions(true); ring.position = p; CATransaction.commit() }
        return TouchSample(id: id, phase: phase, x: Float(p.x), y: Float(p.y), timestamp: t.timestamp, radius: Float(t.majorRadius))
    }
}

struct TouchSurface: UIViewRepresentable {
    let onSamples: ([TouchSample]) -> Void
    let onLayout: (CGSize) -> Void
    var grabbed = false
    var clickSound = false
    func makeUIView(context: Context) -> TouchSurfaceView {
        let v = TouchSurfaceView(); v.onSamples = onSamples; v.onLayout = onLayout; return v
    }
    func updateUIView(_ v: TouchSurfaceView, context: Context) {
        v.onSamples = onSamples; v.onLayout = onLayout; v.clickSound = clickSound; v.setGrabbed(grabbed)
    }
}
