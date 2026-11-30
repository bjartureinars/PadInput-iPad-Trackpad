import Foundation

/// A live link between iPad and Mac on top of any `MessageTransport`:
/// version handshake, heartbeat/ping-pong with RTT stats, timeout detection.
public final class Session: @unchecked Sendable {
    public enum State: Equatable, Sendable { case connecting, connected, closed }

    public var onTouches: (([TouchSample]) -> Void)?
    /// Key, media and keyboard-type messages.
    /// Raw round-trip samples in ms (benchmarking).
    public var onPong: ((Double) -> Void)?
    /// (our send time, peer receive time on ITS clock, our receive time) for one-way delay analysis.
    public var onPongDetail: ((UInt64, UInt64, UInt64) -> Void)?
    public var onKeyboard: ((Message) -> Void)?
    public var onSurface: ((Float, Float) -> Void)?
    public var onLatency: ((LatencySnapshot) -> Void)?
    public var onState: ((State) -> Void)?

    public let role: Role
    private let transport: MessageTransport
    private let lock = NSLock()
    private var state: State = .connecting
    private var stats = LatencyStats()
    private var seq: UInt32 = 0
    private var lastRx = MonotonicClock.nanos()
    private var timer: DispatchSourceTimer?
    private let pingInterval: TimeInterval
    private let timeout: TimeInterval

    public init(transport: MessageTransport, role: Role, pingInterval: TimeInterval = 1.0, timeout: TimeInterval = 3.5) {
        self.transport = transport; self.role = role
        self.pingInterval = pingInterval; self.timeout = timeout
    }

    public var currentState: State { lock.lock(); defer { lock.unlock() }; return state }

    public func start() {
        transport.onMessage = { [weak self] in self?.handle($0) }
        transport.onClose = { [weak self] in self?.transportClosed() }
        transport.start()
        transport.send(.hello(version: WireConstants.version, role: role))
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "PadInput.heartbeat", qos: .userInitiated))
        t.schedule(deadline: .now() + pingInterval, repeating: pingInterval)
        t.setEventHandler { [weak self] in self?.tick() }
        lock.lock(); timer = t; lock.unlock()
        t.resume()
    }

    public func send(_ m: Message) { transport.send(m) }
    public func close() { transport.close() }

    private func tick() {
        // Read the last-receive time BEFORE the clock: the receive thread may update it concurrently, and an unsigned
        // `now - last` with last > now would trap (this crashed the Mac app once over Wi-Fi).
        let last = lockedLastRx(), now = MonotonicClock.nanos()
        let idle = now > last ? Double(now - last) / 1e9 : 0
        if idle > timeout { transport.close(); return }
        sendPing()
    }

    private func lockedLastRx() -> UInt64 { lock.lock(); defer { lock.unlock() }; return lastRx }

    public func sendPing() {
        lock.lock(); seq &+= 1; let s = seq; lock.unlock()
        transport.send(.ping(seq: s, sentNanos: MonotonicClock.nanos()))
    }

    private func handle(_ m: Message) {
        lock.lock(); lastRx = MonotonicClock.nanos(); lock.unlock()
        switch m {
        case .hello(let v, _):
            guard v == WireConstants.version else { transport.close(); return }
            setState(.connected)
        case .ping(let s, let t):
            transport.send(.pong(seq: s, sentNanos: t, recvNanos: MonotonicClock.nanos()))
        case .pong(_, let t, let peer):
            let nowN = MonotonicClock.nanos()
            let ms = Double(nowN &- t) / 1e6
            onPongDetail?(t, peer, nowN)
            onPong?(ms)
            lock.lock(); stats.add(ms); let snap = stats.snapshot; lock.unlock()
            if let snap { onLatency?(snap) }
        case .touches(let s):
            onTouches?(s)
        case .surface(let w, let h):
            onSurface?(w, h)
        case .key, .media, .keyboardType, .tuning, .grab, .text:
            onKeyboard?(m)
        case .handshake, .sealed:
            break   // consumed by SecureTransport; never reaches a Session
        }
    }

    private func transportClosed() {
        lock.lock(); timer?.cancel(); timer = nil; lock.unlock()
        setState(.closed)
    }

    private func setState(_ s: State) {
        lock.lock()
        if state == s || state == .closed { lock.unlock(); return }
        state = s; lock.unlock()
        onState?(s)
    }
}
