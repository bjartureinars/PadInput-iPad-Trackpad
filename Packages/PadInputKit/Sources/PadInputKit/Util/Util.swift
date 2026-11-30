import Foundation

public enum MonotonicClock {
    /// Monotonic nanoseconds (does not tick during sleep).
    @inline(__always) public static func nanos() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
}

public struct LatencySnapshot: Equatable, Sendable {
    public var lastMs: Double
    public var medianMs: Double
    public var p95Ms: Double
    public var samples: Int
}

/// Rolling window of round-trip samples.
public struct LatencyStats {
    private var ring = [Double]()
    private let capacity: Int
    private var next = 0
    private var last = 0.0
    public init(capacity: Int = 200) { self.capacity = capacity }

    public mutating func add(_ ms: Double) {
        last = ms
        if ring.count < capacity { ring.append(ms) } else { ring[next] = ms; next = (next + 1) % capacity }
    }
    public var snapshot: LatencySnapshot? {
        guard !ring.isEmpty else { return nil }
        let s = ring.sorted()
        return LatencySnapshot(lastMs: last, medianMs: s[s.count / 2], p95Ms: s[min(s.count - 1, Int(Double(s.count) * 0.95))], samples: s.count)
    }
}
