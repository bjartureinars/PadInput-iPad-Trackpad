import Foundation
import CoreGraphics

public struct CurvePoint: Equatable, Sendable {
    public var speed: Double   // iPad points / second
    public var gain: Double
    public init(_ speed: Double, _ gain: Double) { self.speed = speed; self.gain = gain }
}

/// Piecewise-linear speed -> gain curve.
public struct PointerCurve: Equatable, Sendable {
    public var points: [CurvePoint]
    public init(points: [CurvePoint]) { self.points = points.sorted { $0.speed < $1.speed } }

    public static let `default` = PointerCurve(points: [
        .init(0, 0.9), .init(50, 1.0), .init(200, 1.4), .init(600, 2.2), .init(1500, 3.4), .init(3000, 4.0),
    ])

    /// `strength` 0 = flat gain of 1 (no acceleration), 1 = this curve, 2 = exaggerated.
    public func scaled(strength: Double) -> PointerCurve {
        PointerCurve(points: points.map { CurvePoint($0.speed, max(0.2, 1 + ($0.gain - 1) * strength)) })
    }

    public func gain(forSpeed v: Double) -> Double {
        guard let first = points.first, let last = points.last else { return 1 }
        if v <= first.speed { return first.gain }
        if v >= last.speed { return last.gain }
        for i in 1..<points.count where v <= points[i].speed {
            let a = points[i - 1], b = points[i]
            let t = (v - a.speed) / (b.speed - a.speed)
            return a.gain + (b.gain - a.gain) * t
        }
        return last.gain
    }
}

public struct PointerAccelerator {
    public var curve: PointerCurve
    public var sensitivity: Double
    private var smoothed = 0.0

    public init(curve: PointerCurve = .default, sensitivity: Double = 1.0) {
        self.curve = curve; self.sensitivity = sensitivity
    }
    public mutating func reset() { smoothed = 0 }

    public mutating func apply(dx: Double, dy: Double, dt: Double) -> (dx: Double, dy: Double) {
        let dist = (dx * dx + dy * dy).squareRoot()
        let v = dist / min(max(dt, 0.002), 0.05)
        smoothed = smoothed == 0 ? v : smoothed * 0.5 + v * 0.5
        let g = curve.gain(forSpeed: smoothed) * sensitivity
        return (dx * g, dy * g)
    }
}

public enum MouseButton: Equatable, Sendable { case left, right }
public enum SwipeDirection: Equatable, Sendable { case up, down, left, right }
public enum ScrollPhase: Equatable, Sendable { case began, changed, ended }
public enum MomentumPhase: Equatable, Sendable { case begin, `continue`, end }

public enum GestureEvent: Equatable, Sendable {
    case pointerMove(dx: Double, dy: Double)
    case buttonDown(MouseButton, clickCount: Int)
    case buttonUp(MouseButton, clickCount: Int)
    /// Pointer movement while the left button is held.
    case drag(dx: Double, dy: Double)
    /// Finger-space scroll deltas in pixels (finger moving down = positive dy). Natural-scroll sign is applied by the injector.
    case scroll(dx: Double, dy: Double, phase: ScrollPhase)
    case momentum(dx: Double, dy: Double, phase: MomentumPhase)
    /// Direction the three fingers moved.
    case swipe3(SwipeDirection)
    /// A hold/press engaged (true) or ended (false): feedback for the iPad. The button events are separate.
    case grab(Bool)
}

public struct GestureConfig: Equatable, Sendable {
    public var tapMaxDuration = 0.28
    public var tapSlop: Float = 10
    public var moveSlop: Float = 2
    public var doubleTapWindow = 0.35
    public var scrollSlop: Float = 4
    public var scrollGain = 1.5
    public var momentumMinSpeed = 120.0     // px/s needed to start momentum
    public var momentumTau = 0.4            // exponential decay time constant (s)
    public var momentumStopSpeed = 15.0
    public var swipeDistance: Float = 45
    public var palmMargin: Float = 22       // touches that BEGIN this close to a surface edge are ignored
    public var swipesEnabled = true
    public var holdToGrab = true            // a finger resting this long starts a drag (mouse down)
    public var holdDelay = 0.45
    public var pressGrabRatio = 0.0         // >0: contact radius growing by this factor grabs (experimental); 0 = off
    public var maxFingers = 4               // more simultaneous contacts are treated as a resting hand
    public init() {}
}

/// Turns raw touch samples into pointer/gesture events. Pure and deterministic: all timing comes from
/// touch timestamps (and `tick(dt:)` for momentum), so it can be replayed from recorded traces.
public struct GestureEngine {
    public var config: GestureConfig
    public var accelerator: PointerAccelerator
    public var surface: (width: Float, height: Float)?

    private struct Finger {
        var start: (x: Float, y: Float)
        var last: (x: Float, y: Float)
        var lastT: Double
        var pending: (x: Float, y: Float) = (0, 0)
        var released = false
    }
    private enum Mode { case idle, pointing, dragCandidate, dragging, multi, ignoring }

    private var fingers: [UInt8: Finger] = [:]
    private var rejected = Set<UInt8>()
    private var mode = Mode.idle
    private var now = 0.0

    private var sessionStart = 0.0
    private var sessionMax = 0
    private var travelExceeded = false
    private var gesture = false

    private var lastTap: (time: Double, count: Int, single: Bool)?
    private var pointerMovedSinceTap = true
    private var dragCount = 1
    private var dragFinger: UInt8 = 0

    private var scrollBegan = false
    private var scrollPending = (x: 0.0, y: 0.0)
    private var swipeAccum = (x: 0.0, y: 0.0)
    private var swipeFired = false
    private var velocity: [(t: Double, dx: Double, dy: Double)] = []

    private var momentum: (vx: Double, vy: Double, started: Bool)?
    private var holdArmed = false, stillElapsed = 0.0, grabbed = false
    private var holdAnchor: (x: Float, y: Float) = (0, 0)
    private var radiusSum = 0.0, radiusCount = 0

    public init(config: GestureConfig = GestureConfig(), accelerator: PointerAccelerator = PointerAccelerator()) {
        self.config = config; self.accelerator = accelerator
    }

    /// True while `tick(dt:)` must keep being called (momentum running).
    public var wantsTick: Bool { momentum != nil || holdArmed }

    /// Forget everything (disconnect). Returns events needed to leave the system clean.
    public mutating func reset() -> [GestureEvent] {
        var out = [GestureEvent]()
        if mode == .dragging { out.append(.buttonUp(.left, clickCount: dragCount)) }
        if grabbed { out.append(.grab(false)); grabbed = false }
        holdArmed = false
        if scrollBegan { out.append(.scroll(dx: 0, dy: 0, phase: .ended)) }
        if let m = momentum, m.started { out.append(.momentum(dx: 0, dy: 0, phase: .end)) }
        fingers.removeAll(); rejected.removeAll(); momentum = nil; mode = .idle
        resetSession(); lastTap = nil; accelerator.reset()
        return out
    }

    private mutating func resetSession() {
        sessionMax = 0; travelExceeded = false; gesture = false
        scrollBegan = false; scrollPending = (0, 0); swipeAccum = (0, 0); swipeFired = false; velocity.removeAll()
    }

    // MARK: Momentum

    public mutating func tick(dt: Double) -> [GestureEvent] {
        var out = [GestureEvent]()
        if holdArmed {
            if fingers.count == 1, mode == .pointing {
                stillElapsed += dt
                // A finger that has already travelled (moved the cursor onto something) must rest a little longer,
                // so ordinary pauses while pointing don't turn into clicks.
                let need = config.holdDelay + (travelExceeded ? 0.35 : 0)
                if stillElapsed >= need { out.append(contentsOf: beginGrab()) }
            } else { holdArmed = false }
        }
        guard var m = momentum else { return out }
        if !m.started { out.append(.momentum(dx: 0, dy: 0, phase: .begin)); m.started = true }
        let decay = exp(-dt / config.momentumTau)
        m.vx *= decay; m.vy *= decay
        if (m.vx * m.vx + m.vy * m.vy).squareRoot() < config.momentumStopSpeed {
            out.append(.momentum(dx: 0, dy: 0, phase: .end)); momentum = nil
        } else {
            out.append(.momentum(dx: m.vx * dt, dy: m.vy * dt, phase: .continue)); momentum = m
        }
        return out
    }

    /// The resting finger becomes a held mouse button: moving drags, lifting drops.
    private mutating func beginGrab() -> [GestureEvent] {
        guard let id = fingers.keys.first else { holdArmed = false; return [] }
        holdArmed = false; grabbed = true; gesture = true
        mode = .dragging; dragCount = 1; dragFinger = id
        accelerator.reset()
        return [.buttonDown(.left, clickCount: 1), .grab(true)]
    }

    // MARK: Touch processing

    public mutating func process(_ samples: [TouchSample]) -> [GestureEvent] {
        var out = [GestureEvent]()
        var point = (x: 0.0, y: 0.0), drag = (x: 0.0, y: 0.0), scroll = (x: 0.0, y: 0.0)
        for s in samples {
            now = max(now, s.timestamp)
            switch s.phase {
            case .began: began(s, &out)
            case .moved: moved(s, &out, &point, &drag, &scroll)
            case .ended, .cancelled: ended(s, &out, flushing: (point, drag, scroll))
                point = (0, 0); drag = (0, 0); scroll = (0, 0)
            case .stationary: break
            }
        }
        // Order matters: movement before button state changes is already emitted inline; flush accumulators last.
        if point != (0, 0) { out.append(.pointerMove(dx: point.x, dy: point.y)) }
        if drag != (0, 0) { out.append(.drag(dx: drag.x, dy: drag.y)) }
        if scroll != (0, 0) { out.append(.scroll(dx: scroll.x * config.scrollGain, dy: scroll.y * config.scrollGain, phase: .changed)) }
        return out
    }

    private func isPalm(_ s: TouchSample) -> Bool {
        guard let sf = surface else { return false }
        let m = config.palmMargin
        return s.x < m || s.y < m || s.x > sf.width - m || s.y > sf.height - m
    }

    private mutating func began(_ s: TouchSample, _ out: inout [GestureEvent]) {
        if let m = momentum {                       // touching stops momentum
            if m.started { out.append(.momentum(dx: 0, dy: 0, phase: .end)) }
            momentum = nil
        }
        if isPalm(s) || fingers.count + rejected.count >= config.maxFingers || sessionMax >= config.maxFingers {
            rejected.insert(s.id)
            if fingers.count + rejected.count > config.maxFingers && mode != .dragging {
                if scrollBegan { out.append(.scroll(dx: 0, dy: 0, phase: .ended)); scrollBegan = false }
                mode = .ignoring
            }
            return
        }
        if fingers.isEmpty {
            resetSession()
            sessionStart = s.timestamp; sessionMax = 1
            accelerator.reset()
            if let lt = lastTap, lt.single, s.timestamp - lt.time < config.doubleTapWindow, !pointerMovedSinceTap {
                mode = .dragCandidate; dragCount = min(lt.count + 1, 3); dragFinger = s.id
            } else { mode = .pointing }
            holdArmed = config.holdToGrab && mode == .pointing
            stillElapsed = 0; holdAnchor = (s.x, s.y); radiusSum = s.radius > 0 ? Double(s.radius) : 0; radiusCount = s.radius > 0 ? 1 : 0
        } else {
            holdArmed = false
            switch mode {
            case .dragging, .ignoring: rejected.insert(s.id); return
            default:
                sessionMax = max(sessionMax, fingers.count + 1)
                if scrollBegan { out.append(.scroll(dx: 0, dy: 0, phase: .ended)); scrollBegan = false; mode = .ignoring }
                else { mode = .multi; scrollPending = (0, 0); swipeAccum = (0, 0); velocity.removeAll() }
            }
        }
        fingers[s.id] = Finger(start: (s.x, s.y), last: (s.x, s.y), lastT: s.timestamp)
    }

    private mutating func moved(_ s: TouchSample, _ out: inout [GestureEvent],
                                _ point: inout (x: Double, y: Double), _ drag: inout (x: Double, y: Double),
                                _ scroll: inout (x: Double, y: Double)) {
        guard var f = fingers[s.id] else { return }
        let dx = s.x - f.last.x, dy = s.y - f.last.y
        let dt = s.timestamp - f.lastT
        f.last = (s.x, s.y); f.lastT = s.timestamp
        let fromStart = hypot(s.x - f.start.x, s.y - f.start.y)
        if fromStart > config.tapSlop { travelExceeded = true }
        defer { fingers[s.id] = f }

        switch mode {
        case .pointing, .dragCandidate:
            if holdArmed && mode == .pointing {
                // Moving restarts the rest timer; only a (nearly) still finger can grab.
                if hypot(s.x - holdAnchor.x, s.y - holdAnchor.y) > 3 { holdAnchor = (s.x, s.y); stillElapsed = 0 }
                if s.radius > 0 {
                    if radiusCount < 3 { radiusSum += Double(s.radius); radiusCount += 1 }
                    else if config.pressGrabRatio > 0, hypot(dx, dy) < 1.5,
                            Double(s.radius) > radiusSum / Double(radiusCount) * config.pressGrabRatio {
                        out.append(contentsOf: beginGrab()); return
                    }
                }
            }
            f.pending.x += dx; f.pending.y += dy
            if !f.released {
                guard hypot(f.pending.x, f.pending.y) > config.moveSlop else { return }
                f.released = true
                if mode == .dragCandidate { out.append(.buttonDown(.left, clickCount: dragCount)); mode = .dragging }
            }
            let a = accelerator.apply(dx: Double(f.pending.x), dy: Double(f.pending.y), dt: max(dt, 0.004))
            f.pending = (0, 0)
            gesture = true
            if mode == .dragging { drag.x += a.dx; drag.y += a.dy } else { point.x += a.dx; point.y += a.dy; pointerMovedSinceTap = true }
        case .dragging:
            guard s.id == dragFinger else { return }
            let a = accelerator.apply(dx: Double(dx), dy: Double(dy), dt: max(dt, 0.004))
            drag.x += a.dx; drag.y += a.dy
        case .multi:
            let n = Double(fingers.count)
            guard fingers.count >= 2 else { return }
            let cx = Double(dx) / n, cy = Double(dy) / n
            if fingers.count == 2 {
                if !scrollBegan {
                    scrollPending.x += cx; scrollPending.y += cy
                    if hypot(scrollPending.x, scrollPending.y) > Double(config.scrollSlop) {
                        scrollBegan = true; gesture = true
                        out.append(.scroll(dx: scrollPending.x * config.scrollGain, dy: scrollPending.y * config.scrollGain, phase: .began))
                    }
                } else { scroll.x += cx; scroll.y += cy }
                if scrollBegan {
                    velocity.append((s.timestamp, cx * config.scrollGain, cy * config.scrollGain))
                    velocity.removeAll { s.timestamp - $0.t > 0.1 }
                }
            } else if !swipeFired && config.swipesEnabled {
                swipeAccum.x += cx; swipeAccum.y += cy
                if hypot(swipeAccum.x, swipeAccum.y) > Double(config.swipeDistance) {
                    swipeFired = true; gesture = true
                    out.append(.swipe3(abs(swipeAccum.x) > abs(swipeAccum.y) ? (swipeAccum.x < 0 ? .left : .right)
                                                                           : (swipeAccum.y < 0 ? .up : .down)))
                }
            }
        case .idle, .ignoring: break
        }
    }

    private mutating func ended(_ s: TouchSample, _ out: inout [GestureEvent],
                                flushing pending: ((x: Double, y: Double), (x: Double, y: Double), (x: Double, y: Double))) {
        if rejected.remove(s.id) != nil { return }
        guard fingers[s.id] != nil else { return }
        holdArmed = false
        // Emit movement accumulated earlier in this frame before the state change.
        if pending.0 != (0, 0) { out.append(.pointerMove(dx: pending.0.x, dy: pending.0.y)) }
        if pending.1 != (0, 0) { out.append(.drag(dx: pending.1.x, dy: pending.1.y)) }
        if pending.2 != (0, 0) { out.append(.scroll(dx: pending.2.x * config.scrollGain, dy: pending.2.y * config.scrollGain, phase: .changed)) }

        if mode == .dragging && s.id == dragFinger {
            out.append(.buttonUp(.left, clickCount: dragCount)); lastTap = nil; mode = .ignoring
            if grabbed { out.append(.grab(false)); grabbed = false }
        } else if mode == .multi && scrollBegan {
            out.append(.scroll(dx: 0, dy: 0, phase: .ended))
            scrollBegan = false; mode = .ignoring
            if let last = velocity.last, s.timestamp - last.t < 0.08, let first = velocity.first, last.t > first.t || velocity.count > 1 {
                let span = max(last.t - first.t, 0.03)
                let vx = velocity.reduce(0) { $0 + $1.dx } / span, vy = velocity.reduce(0) { $0 + $1.dy } / span
                if hypot(vx, vy) > config.momentumMinSpeed {
                    let k = min(1, 6000 / hypot(vx, vy))   // cap fling speed
                    momentum = (vx * k, vy * k, false)
                }
            }
            velocity.removeAll()
        }
        fingers[s.id] = nil

        if fingers.isEmpty {
            if scrollBegan { out.append(.scroll(dx: 0, dy: 0, phase: .ended)); scrollBegan = false }
            let tapOK = !travelExceeded && !gesture && s.timestamp - sessionStart < config.tapMaxDuration
            if tapOK && (mode == .pointing || mode == .dragCandidate || mode == .multi) {
                switch sessionMax {
                case 1:
                    var count = 1
                    if mode == .dragCandidate { count = dragCount }
                    else if let lt = lastTap, lt.single, s.timestamp - lt.time < config.doubleTapWindow, !pointerMovedSinceTap { count = min(lt.count + 1, 3) }
                    out.append(.buttonDown(.left, clickCount: count)); out.append(.buttonUp(.left, clickCount: count))
                    lastTap = (s.timestamp, count, true); pointerMovedSinceTap = false
                case 2:
                    out.append(.buttonDown(.right, clickCount: 1)); out.append(.buttonUp(.right, clickCount: 1))
                    lastTap = nil
                default: break
                }
            }
            mode = .idle
            resetSession()
        }
    }
}

public enum DisplayGeometry {
    /// Keep `p` on the union of `rects`; outside, snap to the nearest point on the closest rect.
    public static func clamp(_ p: (x: Double, y: Double), to rects: [CGRect]) -> (x: Double, y: Double) {
        guard !rects.isEmpty else { return p }
        var best = p, bestD = Double.infinity
        for r in rects {
            let cx = min(max(p.x, r.minX), r.maxX - 1), cy = min(max(p.y, r.minY), r.maxY - 1)
            let d = (cx - p.x) * (cx - p.x) + (cy - p.y) * (cy - p.y)
            if d == 0 { return p }
            if d < bestD { bestD = d; best = (cx, cy) }
        }
        return best
    }
}
