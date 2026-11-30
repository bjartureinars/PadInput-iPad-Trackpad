import XCTest
@testable import PadInputKit

/// Builds synthetic traces: fingers described as timed paths.
struct TraceBuilder {
    var frames: [TouchTrace.Frame] = []
    var surface: (Float, Float) = (1194, 834)
    mutating func add(t: Double, _ id: UInt8, _ phase: TouchPhase, _ x: Float, _ y: Float) {
        frames.append(.init(t: t, samples: [.init(id: id, phase: phase.rawValue, x: x, y: y, ts: 100 + t)]))
    }
    /// Straight move of finger `id`, 120 Hz.
    mutating func line(from t0: Double, dur: Double, ids: [UInt8], dx: Float, dy: Float, startX: Float = 500, startY: Float = 400) {
        let n = max(Int(dur * 120), 1)
        for i in 1...n {
            let f = Float(i) / Float(n), t = t0 + dur * Double(f)
            frames.append(.init(t: t, samples: ids.enumerated().map { k, id in
                .init(id: id, phase: TouchPhase.moved.rawValue, x: startX + Float(k) * 60 + dx * f, y: startY + dy * f, ts: 100 + t)
            }))
        }
    }
    mutating func down(_ t: Double, ids: [UInt8], startX: Float = 500, startY: Float = 400) {
        frames.append(.init(t: t, samples: ids.enumerated().map { k, id in
            .init(id: id, phase: TouchPhase.began.rawValue, x: startX + Float(k) * 60, y: startY, ts: 100 + t) }))
    }
    mutating func up(_ t: Double, ids: [UInt8], x: Float = 500, y: Float = 400) {
        frames.append(.init(t: t, samples: ids.enumerated().map { k, id in
            .init(id: id, phase: TouchPhase.ended.rawValue, x: x + Float(k) * 60, y: y, ts: 100 + t) }))
    }
    var trace: TouchTrace { var t = TouchTrace(surface: surface); t.frames = frames; return t }
    var events: [GestureEvent] { TraceReplayer.replay(trace).map(\.event) }
}

final class GestureEngineTests: XCTestCase {
    // MARK: Hold to grab / press harder

    func testHoldToGrabDragsAndDrops() {
        var b = TraceBuilder(); b.down(0, ids: [0])
        b.line(from: 1.0, dur: 0.3, ids: [0], dx: 120, dy: 0)       // nothing happens for 1 s, then the finger moves
        b.up(1.4, ids: [0], x: 620)
        let e = b.events
        XCTAssertEqual(e.first, .buttonDown(.left, clickCount: 1))
        XCTAssertEqual(e[1], .grab(true))
        XCTAssertTrue(e.contains { if case .drag = $0 { return true }; return false })
        XCTAssertFalse(e.contains { if case .pointerMove = $0 { return true }; return false })
        XCTAssertEqual(Array(e.suffix(2)), [.buttonUp(.left, clickCount: 1), .grab(false)])
        assertBalanced(e)
    }

    func testHoldDelayIsRespected() {
        var b = TraceBuilder(); b.down(0, ids: [0]); b.up(0.40, ids: [0])          // lifted before 0.45 s: not a grab (and too long for a tap)
        XCTAssertEqual(b.events, [])
        var c = TraceBuilder(); c.down(0, ids: [0]); c.up(0.60, ids: [0])          // held past 0.45 s: grab then release = a held click
        XCTAssertEqual(c.events, [.buttonDown(.left, clickCount: 1), .grab(true), .buttonUp(.left, clickCount: 1), .grab(false)])
    }

    func testMovingKeepsRestartingTheHold() {
        var b = TraceBuilder(); b.down(0, ids: [0]); b.line(from: 0.05, dur: 1.2, ids: [0], dx: 300, dy: 0); b.up(1.3, ids: [0], x: 800)
        XCTAssertFalse(b.events.contains(.grab(true)))              // never rested long enough
    }

    func testRestingAfterMovingGrabsAfterALongerPause() {
        var b = TraceBuilder(); b.down(0, ids: [0]); b.line(from: 0.05, dur: 0.3, ids: [0], dx: 100, dy: 0)
        b.up(1.0, ids: [0], x: 600)                                  // rested only 0.65 s after moving (needs 0.8 s): no grab
        XCTAssertFalse(b.events.contains(.grab(true)))
        var c = TraceBuilder(); c.down(0, ids: [0]); c.line(from: 0.05, dur: 0.3, ids: [0], dx: 100, dy: 0); c.up(1.6, ids: [0], x: 600)
        let e = c.events
        XCTAssertTrue(e.contains(.grab(true)))
        XCTAssertEqual(Array(e.suffix(2)), [.buttonUp(.left, clickCount: 1), .grab(false)])
        assertBalanced(e)
    }

    func testSecondFingerCancelsTheHold() {
        var b = TraceBuilder(); b.down(0, ids: [0]); b.down(0.2, ids: [1], startX: 700); b.up(1.5, ids: [0, 1])
        XCTAssertFalse(b.events.contains(.grab(true)))
    }

    func testHoldCanBeDisabled() {
        var cfg = GestureConfig(); cfg.holdToGrab = false
        var b = TraceBuilder(); b.down(0, ids: [0]); b.up(2, ids: [0])
        XCTAssertEqual(TraceReplayer.replay(b.trace, engine: GestureEngine(config: cfg)).map(\.event), [])
    }

    func testPressingHarderGrabsWhenEnabled() {
        var t = TouchTrace(surface: (1194, 834))
        func f(_ t0: Double, _ ph: TouchPhase, _ x: Float, _ r: Float) -> TouchTrace.Frame {
            .init(t: t0, samples: [.init(id: 0, phase: ph.rawValue, x: x, y: 400, ts: 100 + t0, r: r)])
        }
        t.frames = [f(0, .began, 500, 10), f(0.02, .moved, 500.5, 10.2), f(0.04, .moved, 500.5, 10.1), f(0.06, .moved, 501, 10.3),
                    f(0.10, .moved, 501, 15.5),                       // contact grows ~50%: pressed harder
                    f(0.14, .moved, 520, 15.5), f(0.2, .ended, 520, 15.5)]
        var cfg = GestureConfig(); cfg.pressGrabRatio = 1.35
        let on = TraceReplayer.replay(t, engine: GestureEngine(config: cfg)).map(\.event)
        XCTAssertEqual(on.first, .buttonDown(.left, clickCount: 1))
        XCTAssertTrue(on.contains { if case .drag = $0 { return true }; return false })
        let off = TraceReplayer.replay(t).map(\.event)                       // default: pressure grab is off
        XCTAssertFalse(off.contains(.grab(true)))
    }

    func testSingleTapClicks() {
        var b = TraceBuilder(); b.down(0, ids: [0]); b.up(0.08, ids: [0])
        XCTAssertEqual(b.events, [.buttonDown(.left, clickCount: 1), .buttonUp(.left, clickCount: 1)])
    }
    func testJitterWithinSlopDoesNotMoveCursor() {
        var b = TraceBuilder(); b.down(0, ids: [0]); b.line(from: 0.02, dur: 0.05, ids: [0], dx: 1, dy: 1); b.up(0.1, ids: [0], x: 501, y: 401)
        let e = b.events
        XCTAssertFalse(e.contains { if case .pointerMove = $0 { return true }; return false })
        XCTAssertEqual(e.count, 2)
    }
    func testLongTouchIsNotATap() {
        var cfg = GestureConfig(); cfg.holdToGrab = false      // with hold-to-grab on, a long rest is a grab (tested separately)
        var b = TraceBuilder(); b.down(0, ids: [0]); b.up(0.6, ids: [0])
        XCTAssertEqual(TraceReplayer.replay(b.trace, engine: GestureEngine(config: cfg)).map(\.event), [])
    }
    func testDoubleTapIsClickCount2() {
        var b = TraceBuilder()
        b.down(0, ids: [0]); b.up(0.06, ids: [0]); b.down(0.2, ids: [0]); b.up(0.26, ids: [0])
        XCTAssertEqual(b.events, [.buttonDown(.left, clickCount: 1), .buttonUp(.left, clickCount: 1),
                                  .buttonDown(.left, clickCount: 2), .buttonUp(.left, clickCount: 2)])
    }
    func testTwoTapsFarApartInTimeAreSeparate() {
        var b = TraceBuilder()
        b.down(0, ids: [0]); b.up(0.06, ids: [0]); b.down(1.0, ids: [0]); b.up(1.06, ids: [0])
        XCTAssertEqual(b.events.filter { $0 == .buttonDown(.left, clickCount: 1) }.count, 2)
    }
    func testTapAndDrag() {
        var b = TraceBuilder()
        b.down(0, ids: [0]); b.up(0.06, ids: [0])
        b.down(0.2, ids: [0]); b.line(from: 0.25, dur: 0.3, ids: [0], dx: 120, dy: 0); b.up(0.6, ids: [0], x: 620)
        let e = b.events
        XCTAssertEqual(e[0...1].map { $0 }, [.buttonDown(.left, clickCount: 1), .buttonUp(.left, clickCount: 1)])
        XCTAssertEqual(e[2], .buttonDown(.left, clickCount: 2))
        XCTAssertEqual(e.last, .buttonUp(.left, clickCount: 2))
        var dragX = 0.0
        for case .drag(let dx, _) in e { dragX += dx }
        XCTAssertGreaterThan(dragX, 100)
        XCTAssertFalse(e.contains { if case .pointerMove = $0 { return true }; return false })
    }
    func testPointerMoveAfterTapBreaksDoubleTap() {
        var b = TraceBuilder()
        b.down(0, ids: [0]); b.up(0.06, ids: [0]); b.down(0.1, ids: [0]); b.line(from: 0.12, dur: 0.1, ids: [0], dx: 80, dy: 0); b.up(0.3, ids: [0], x: 580)
        // second touch directly after tap: tap-and-drag, so a drag; but a move *between* taps must not chain.
        var c = TraceBuilder()
        c.down(0, ids: [0]); c.line(from: 0.01, dur: 0.1, ids: [0], dx: 60, dy: 0); c.up(0.12, ids: [0], x: 560)
        c.down(0.2, ids: [0]); c.up(0.25, ids: [0])
        XCTAssertTrue(c.events.contains(.buttonDown(.left, clickCount: 1)))
        XCTAssertFalse(c.events.contains(.buttonDown(.left, clickCount: 2)))
    }
    func testTwoFingerTapIsRightClick() {
        var b = TraceBuilder(); b.down(0, ids: [0, 1]); b.up(0.09, ids: [0, 1])
        XCTAssertEqual(b.events, [.buttonDown(.right, clickCount: 1), .buttonUp(.right, clickCount: 1)])
    }
    func testTwoFingerScrollHasPhasesAndMomentum() {
        var b = TraceBuilder(); b.down(0, ids: [0, 1]); b.line(from: 0.02, dur: 0.25, ids: [0, 1], dx: 0, dy: 200); b.up(0.28, ids: [0, 1], y: 600)
        let e = b.events
        guard case .scroll(_, _, .began)? = e.first(where: { if case .scroll = $0 { return true }; return false }) else { return XCTFail("no began") }
        XCTAssertTrue(e.contains { if case .scroll(_, _, .ended) = $0 { return true }; return false })
        var total = 0.0
        for case .scroll(_, let dy, _) in e { total += dy }
        XCTAssertGreaterThan(total, 200)       // finger moved 200 pt down, gain 1.5
        let mom = e.compactMap { ev -> MomentumPhase? in if case .momentum(_, _, let p) = ev { return p }; return nil }
        XCTAssertEqual(mom.first, .begin); XCTAssertEqual(mom.last, .end)
        XCTAssertTrue(mom.contains(.continue))
        XCTAssertFalse(e.contains(.buttonDown(.right, clickCount: 1)))
    }
    func testSlowScrollEndHasNoMomentum() {
        var b = TraceBuilder(); b.down(0, ids: [0, 1]); b.line(from: 0.02, dur: 0.25, ids: [0, 1], dx: 0, dy: 60); b.up(0.8, ids: [0, 1], y: 460)
        XCTAssertFalse(b.events.contains { if case .momentum = $0 { return true }; return false })
    }
    func testNewTouchCancelsMomentum() {
        var b = TraceBuilder(); b.down(0, ids: [0, 1]); b.line(from: 0.02, dur: 0.2, ids: [0, 1], dx: 0, dy: 300); b.up(0.23, ids: [0, 1], y: 700)
        b.down(0.40, ids: [2], startX: 300, startY: 300); b.up(0.45, ids: [2], x: 300, y: 300)
        let e = b.events
        let mom = e.compactMap { ev -> MomentumPhase? in if case .momentum(_, _, let p) = ev { return p }; return nil }
        XCTAssertEqual(mom.last, .end)
        // momentum must have been cut short by the touch (~0.17 s of ticks), not run for seconds
        XCTAssertLessThan(mom.filter { $0 == .continue }.count, 40)
    }
    func testThreeFingerSwipes() {
        let cases: [(Float, Float, SwipeDirection)] = [(0, -120, .up), (0, 120, .down), (-120, 0, .left), (120, 0, .right)]
        for (dx, dy, dir) in cases {
            var b = TraceBuilder(); b.down(0, ids: [0, 1, 2]); b.line(from: 0.02, dur: 0.2, ids: [0, 1, 2], dx: dx, dy: dy); b.up(0.25, ids: [0, 1, 2])
            XCTAssertEqual(b.events.filter { if case .swipe3 = $0 { return true }; return false }, [.swipe3(dir)], "\(dir)")
        }
    }
    func testThreeFingerSwipeFiresOncePerGesture() {
        var b = TraceBuilder(); b.down(0, ids: [0, 1, 2]); b.line(from: 0.02, dur: 0.6, ids: [0, 1, 2], dx: 400, dy: 0); b.up(0.7, ids: [0, 1, 2])
        XCTAssertEqual(b.events.filter { if case .swipe3 = $0 { return true }; return false }.count, 1)
    }
    func testEdgeTouchIsRejectedAsPalm() {
        var b = TraceBuilder(); b.down(0, ids: [0], startX: 5, startY: 400); b.line(from: 0.02, dur: 0.1, ids: [0], dx: 100, dy: 0, startX: 5); b.up(0.2, ids: [0], x: 105)
        XCTAssertEqual(b.events, [])
    }
    func testRestingPalmDoesNotTurnPointIntoScroll() {
        var b = TraceBuilder()
        b.down(0, ids: [9], startX: 300, startY: 830)           // palm at the bottom edge
        b.down(0.05, ids: [0]); b.line(from: 0.06, dur: 0.2, ids: [0], dx: 100, dy: 0); b.up(0.3, ids: [0], x: 600)
        let e = b.events
        XCTAssertTrue(e.contains { if case .pointerMove = $0 { return true }; return false })
        XCTAssertFalse(e.contains { if case .scroll = $0 { return true }; return false })
    }
    func testFiveFingersIgnored() {
        var b = TraceBuilder(); b.down(0, ids: [0, 1, 2, 3, 4]); b.line(from: 0.02, dur: 0.2, ids: [0, 1, 2, 3, 4], dx: 100, dy: 0, startX: 300); b.up(0.3, ids: [0, 1, 2, 3, 4])
        XCTAssertFalse(b.events.contains { if case .swipe3 = $0 { return true }; return false })
    }

    // MARK: Trace round trip + invariants

    func testTraceJSONRoundTripAndDeterministicReplay() throws {
        var b = TraceBuilder(); b.down(0, ids: [0, 1]); b.line(from: 0.02, dur: 0.25, ids: [0, 1], dx: 0, dy: 150); b.up(0.28, ids: [0, 1], y: 550)
        let data = try b.trace.encoded()
        let back = try TouchTrace.decode(data)
        XCTAssertEqual(back, b.trace)
        XCTAssertEqual(TraceReplayer.replay(back), TraceReplayer.replay(b.trace))
    }

    /// Whatever the input, after the trace ends no button is held and no scroll/momentum is left open.
    func assertBalanced(_ events: [GestureEvent], file: StaticString = #filePath, line: UInt = #line) {
        var held = [MouseButton: Int](), scroll = false, mom = false
        for e in events {
            switch e {
            case .buttonDown(let b, _): held[b, default: 0] += 1
            case .buttonUp(let b, _): held[b, default: 0] -= 1
            case .grab: break
            case .scroll(_, _, let p): scroll = p != .ended
            case .momentum(_, _, let p): mom = p != .end
            default: break
            }
        }
        XCTAssertTrue(held.values.allSatisfy { $0 == 0 }, "unbalanced buttons", file: file, line: line)
        XCTAssertFalse(scroll || mom, "open scroll/momentum", file: file, line: line)
    }

    func testRandomTracesLeaveSystemClean() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            var t = TouchTrace(surface: (1194, 834))
            var down = Set<UInt8>(); var time = 0.0
            for _ in 0..<Int.random(in: 5...120, using: &rng) {
                time += Double.random(in: 0.002...0.9, using: &rng)
                let id = UInt8.random(in: 0...5, using: &rng)
                let phase: TouchPhase = !down.contains(id) ? .began : [.moved, .moved, .moved, .ended, .cancelled].randomElement(using: &rng)!
                if phase == .began { down.insert(id) } else if phase != .moved { down.remove(id) }
                t.frames.append(.init(t: time, samples: [.init(id: id, phase: phase.rawValue, x: .random(in: 0...1194, using: &rng), y: .random(in: 0...834, using: &rng), ts: 100 + time, r: .random(in: 5...20, using: &rng))]))
            }
            let ev = TraceReplayer.replay(t).map(\.event)
            assertBalanced(ev)
        }
    }

    /// Drop recorded traces into Tests/PadInputKitTests/Fixtures/*.json; they are replayed and checked for invariants.
    func testRecordedFixturesReplayCleanly() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?.filter { $0.pathExtension == "json" } ?? []
        for f in files { assertBalanced(TraceReplayer.replay(try TouchTrace.decode(Data(contentsOf: f))).map(\.event)) }
    }
}
