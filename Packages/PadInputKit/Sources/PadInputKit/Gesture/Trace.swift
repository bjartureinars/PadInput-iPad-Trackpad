import Foundation

/// A recording of raw touch input. Contains only touch geometry — never typed content.
public struct TouchTrace: Codable, Equatable, Sendable {
    public struct Frame: Codable, Equatable, Sendable {
        public var t: Double                 // arrival time in seconds from the start of the recording
        public var samples: [Sample]
    }
    public struct Sample: Codable, Equatable, Sendable {
        public var id: UInt8, phase: UInt8
        public var x: Float, y: Float
        public var ts: Double
        public var r: Float?          // contact radius (older traces have none)
    }
    public var version = 1
    public var surfaceWidth: Float?
    public var surfaceHeight: Float?
    public var frames: [Frame] = []
    public init(surface: (Float, Float)? = nil) { surfaceWidth = surface?.0; surfaceHeight = surface?.1 }

    public func encoded() throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return try e.encode(self)
    }
    public static func decode(_ d: Data) throws -> TouchTrace { try JSONDecoder().decode(TouchTrace.self, from: d) }
}

public final class TraceRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var trace = TouchTrace()
    private var t0: UInt64 = 0
    private var started = false
    public init() {}

    public func setSurface(_ w: Float, _ h: Float) { lock.lock(); trace.surfaceWidth = w; trace.surfaceHeight = h; lock.unlock() }

    public func add(_ samples: [TouchSample]) {
        lock.lock(); defer { lock.unlock() }
        let now = MonotonicClock.nanos()
        if !started { started = true; t0 = now }
        trace.frames.append(.init(t: Double(now - t0) / 1e9, samples: samples.map {
            .init(id: $0.id, phase: $0.phase.rawValue, x: $0.x, y: $0.y, ts: $0.timestamp, r: $0.radius)
        }))
    }

    public func finish() -> TouchTrace { lock.lock(); defer { lock.unlock() }; return trace }
}

public enum TraceReplayer {
    public struct Timed: Equatable { public var t: Double; public var event: GestureEvent }

    /// Feeds a trace through an engine, running momentum ticks at 125 Hz between frames and after the end.
    public static func replay(_ trace: TouchTrace, engine start: GestureEngine = GestureEngine()) -> [Timed] {
        var engine = start
        if let w = trace.surfaceWidth, let h = trace.surfaceHeight { engine.surface = (w, h) }
        var out = [Timed]()
        let dt = 0.008
        var clock = 0.0
        func advance(to target: Double) {
            while engine.wantsTick && clock + dt <= target {
                clock += dt; for e in engine.tick(dt: dt) { out.append(.init(t: clock, event: e)) }
            }
            clock = max(clock, target)
        }
        for f in trace.frames {
            advance(to: f.t)
            let samples = f.samples.map { TouchSample(id: $0.id, phase: TouchPhase(rawValue: $0.phase) ?? .cancelled, x: $0.x, y: $0.y, timestamp: $0.ts, radius: $0.r ?? 0) }
            for e in engine.process(samples) { out.append(.init(t: f.t, event: e)) }
        }
        advance(to: clock + 6)
        for e in engine.reset() { out.append(.init(t: clock, event: e)) }
        return out
    }
}
