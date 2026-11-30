import Foundation
import PadInputKit

enum Link: String { case usb = "USB", wifi = "Wi-Fi" }

/// Supervises the link to the iPad: USB (usbmuxd) first, Wi-Fi (Bonjour + encrypted channel) as fallback.
/// Reconnects forever (replug, relaunch, sleep/wake).
final class Coordinator: @unchecked Sendable {
    enum Status: Equatable { case noDevice, waitingForApp, connected }

    var onChange: (() -> Void)?
    let injector = InputInjector()
    let store = KeychainPairingStore(service: "com.padinput.PadInputMac.pairings")
    static var deviceName: String { Host.current().localizedName ?? "Mac" }

    private let lock = NSLock()
    private let monitor = UsbmuxDeviceMonitor()
    private let browser = WifiBrowser()
    private var running = false
    private var _status: Status = .noDevice
    private var _link: Link = .usb
    private var _latency: LatencySnapshot?
    private var session: Session?
    private var engine = GestureEngine()
    private var tuning = Tuning()
    private var tickTimer: DispatchSourceTimer?
    private var lastTick = MonotonicClock.nanos()
    private var recorder: TraceRecorder?
    private var lastSurface: (Float, Float)?
    private var browsing = false
    private var emptyScans = 0
    private var lastGood: (peer: String, record: Data)?
    private var benchSamples: [Double]?
    private var benchDetail: [(UInt64, UInt64, UInt64)]?

    var status: Status { lock.lock(); defer { lock.unlock() }; return _status }
    var link: Link { lock.lock(); defer { lock.unlock() }; return _link }
    var latency: LatencySnapshot? { lock.lock(); defer { lock.unlock() }; return _latency }

    var wifiEnabled: Bool {
        get { (UserDefaults.standard.object(forKey: "wifiEnabled") as? Bool) ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "wifiEnabled"); kick() }
    }

    func start() {
        lock.lock(); if running { lock.unlock(); return }; running = true; lock.unlock()
        monitor.onChange = { [weak self] in
            guard let self else { return }
            // A cable appeared while on Wi-Fi: switch to the lower-latency USB link.
            if !monitor.devices.isEmpty, link == .wifi, status == .connected { kick() }
            onChange?()
        }
        monitor.start()
        let t = Thread { [self] in superviseLoop() }
        t.name = "PadInput.supervisor"; t.start()
    }

    func stop() {
        lock.lock(); running = false; let s = session; lock.unlock()
        s?.close(); monitor.stop(); browser.stop(); injector.releaseAll()
    }

    /// Drop the current link (after wake, setting change...) so the supervisor re-establishes it.
    func kick() { lock.lock(); let s = session; lock.unlock(); s?.close() }

    private var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    private func set(_ s: Status, link l: Link? = nil) {
        lock.lock()
        let changed = _status != s || (l != nil && _link != l!)
        _status = s; if let l { _link = l }
        if s != .connected { _latency = nil }
        lock.unlock()
        if changed { onChange?() }
    }

    // MARK: Supervisor

    private func superviseLoop() {
        while isRunning {
            if let dev = monitor.devices.first {
                stopBrowsing()
                runUSB(dev)
            } else if wifiEnabled, !store.all().isEmpty {
                startBrowsing()
                if !runWifi() { set(.noDevice); Thread.sleep(forTimeInterval: 0.8) }
            } else {
                stopBrowsing()
                set(.noDevice); Thread.sleep(forTimeInterval: 0.5)
            }
        }
    }

    private func startBrowsing() { if !browsing { browsing = true; emptyScans = 0; browser.peerToPeer = false; browser.start() } }
    private func stopBrowsing() { if browsing { browsing = false; browser.stop() } }

    /// Infrastructure Wi-Fi (same network) is tried first: it has far lower jitter than the direct peer-to-peer path.
    /// Only if no iPad shows up for ~6 s do we also browse peer-to-peer (no shared network).
    private func widenToPeerToPeer() {
        guard !browser.peerToPeer else { return }
        browser.stop(); browser.peerToPeer = true; browser.start()
    }

    private func runUSB(_ dev: UsbmuxDevice) {
        let fd: Int32
        do { fd = try Usbmux.connect(deviceID: dev.id, port: WireConstants.defaultPort) }
        catch { set(.waitingForApp, link: .usb); Thread.sleep(forTimeInterval: 0.7); return }
        let done = DispatchSemaphore(value: 0)
        let s = makeSession(FDTransport(fd: fd), role: .mac, link: .usb, done: done)
        s.start()
        done.wait()
        finishSession()
    }

    /// Try each discovered iPad with each pairing. Returns true if a session ran.
    private func runWifi() -> Bool {
        let peers = browser.peers
        let records = store.all()
        guard !peers.isEmpty else {
            emptyScans += 1
            if emptyScans >= 8 { widenToPeerToPeer() }
            return false
        }
        set(.waitingForApp, link: .wifi)
        let orderedPeers = peers.sorted { ($0.name == lastGood?.peer ? 0 : 1) < ($1.name == lastGood?.peer ? 0 : 1) }
        let orderedRecords = records.sorted { ($0.id == lastGood?.record ? 0 : 1) < ($1.id == lastGood?.record ? 0 : 1) }
        for peer in orderedPeers {
            for rec in orderedRecords {
                guard isRunning, monitor.devices.isEmpty else { return false }
                guard let t = WifiBrowser.connect(to: peer, peerToPeer: browser.peerToPeer) else { continue }
                let done = DispatchSemaphore(value: 0)
                let sec = SecureTransport(inner: t, role: .client(credential: rec), deviceName: Coordinator.deviceName)
                let connected = Flag()
                sec.onReady = { [weak self] in
                    guard let self else { return }
                    connected.value = true
                    lock.lock(); lastGood = (peer.name, rec.id); lock.unlock()
                    let s = makeSession(sec, role: .mac, link: .wifi, done: done)   // before the next frame is processed
                    s.start()
                }
                sec.onClose = { done.signal() }
                sec.onFailure = { _ in done.signal() }
                sec.start()
                done.wait()
                finishSession()
                if connected.value { return true }
            }
        }
        Thread.sleep(forTimeInterval: 0.5)
        return true
    }

    private final class Flag: @unchecked Sendable { var value = false }

    private func makeSession(_ transport: MessageTransport, role: Role, link l: Link, done: DispatchSemaphore) -> Session {
        let s = Session(transport: transport, role: role, timeout: l == .wifi ? 5.0 : 3.5)
        lock.lock(); engine = GestureEngine(); applyTuningLocked(); lock.unlock()
        s.onTouches = { [weak self] samples in self?.handle(samples) }
        s.onKeyboard = { [weak self] m in
            if case .tuning(let t) = m { self?.setTuning(t) } else { self?.injector.handleKeyboard(m) }
        }
        s.onSurface = { [weak self] w, h in
            guard let self else { return }
            lock.lock(); engine.surface = (w, h); lastSurface = (w, h); let r = recorder; lock.unlock()
            r?.setSurface(w, h)
        }
        s.onPong = { [weak self] ms in
            guard let self else { return }
            lock.lock(); benchSamples?.append(ms); lock.unlock()
        }
        s.onPongDetail = { [weak self] a, b, c in
            guard let self else { return }
            lock.lock(); benchDetail?.append((a, b, c)); lock.unlock()
        }
        s.onLatency = { [weak self] snap in
            guard let self else { return }
            lock.lock(); _latency = snap; lock.unlock(); onChange?()
        }
        s.onState = { [weak self] st in
            switch st {
            case .connected: self?.set(.connected, link: l)
            case .closed: self?.resetEngine(); done.signal()
            case .connecting: break
            }
        }
        lock.lock(); session = s; lock.unlock()
        return s
    }

    private func finishSession() {
        lock.lock(); session = nil; lock.unlock()
        resetEngine()
        set(.waitingForApp)
        Thread.sleep(forTimeInterval: 0.3)
    }

    // MARK: Tuning

    private func setTuning(_ t: Tuning) { lock.lock(); tuning = t; applyTuningLocked(); lock.unlock() }

    private func applyTuningLocked() {
        engine.accelerator.sensitivity = Double(tuning.pointerSpeed)
        engine.accelerator.curve = PointerCurve.default.scaled(strength: Double(tuning.acceleration))
        var c = GestureConfig(); c.scrollGain = 1.5 * Double(tuning.scrollSpeed); c.swipesEnabled = tuning.swipes
        c.holdToGrab = tuning.holdToGrab; c.holdDelay = Double(tuning.holdDelay); c.pressGrabRatio = tuning.pressToGrab ? 1.35 : 0
        engine.config = c
        injector.scrollDirection = Int(tuning.scrollDirection)
    }

    // MARK: Input

    /// Flush engine state (closes held buttons / scroll sequences) and release everything.
    private func resetEngine() {
        lock.lock(); let ev = engine.reset(); lock.unlock()
        dispatch(ev)
        injector.releaseAll()
    }

    private func handle(_ samples: [TouchSample]) {
        lock.lock()
        let events = engine.process(samples)
        let r = recorder
        let needTimer = engine.wantsTick
        lock.unlock()
        r?.add(samples)
        dispatch(events)
        if needTimer { startTimer() }
    }

    private func startTimer() {
        lock.lock(); defer { lock.unlock() }
        guard tickTimer == nil else { return }
        lastTick = MonotonicClock.nanos()
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "PadInput.momentum", qos: .userInteractive))
        t.schedule(deadline: .now(), repeating: .milliseconds(8), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.tick() }
        tickTimer = t
        t.resume()
    }

    private func tick() {
        let n = MonotonicClock.nanos()
        lock.lock()
        let dt = Double(n - lastTick) / 1e9; lastTick = n
        let events = engine.tick(dt: dt)
        if !engine.wantsTick { tickTimer?.cancel(); tickTimer = nil }
        lock.unlock()
        dispatch(events)
    }

    /// Inject input events; `grab` events go back to the iPad so it can show and play its cue.
    private func dispatch(_ events: [GestureEvent]) {
        for e in events {
            if case .grab(let on) = e { lock.lock(); let s = session; lock.unlock(); s?.send(.grab(on: on)) }
            else { injector.handle(e) }
        }
    }

    // MARK: Trace recording (touch geometry only)

    var isRecording: Bool { lock.lock(); defer { lock.unlock() }; return recorder != nil }

    func startRecording() {
        let r = TraceRecorder()
        lock.lock(); if let s = lastSurface { r.setSurface(s.0, s.1) }; recorder = r; lock.unlock()
    }

    /// Stops recording and writes JSON to ~/Library/Application Support/PadInput/Traces. Returns the file URL.
    func stopRecording() -> URL? {
        lock.lock(); let r = recorder; recorder = nil; lock.unlock()
        guard let trace = r?.finish(), !trace.frames.isEmpty,
              let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("PadInput/Traces", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let url = dir.appendingPathComponent("trace-\(f.string(from: Date())).json")
        guard let data = try? trace.encoded(), (try? data.write(to: url)) != nil else { return nil }
        return url
    }

    // MARK: Benchmark (debug): ping the iPad `count` times and report round-trip statistics.

    func bench(count: Int, interval: TimeInterval, completion: @escaping (String) -> Void) {
        lock.lock(); let s = session; let l = _link; benchSamples = []; benchDetail = []; lock.unlock()
        guard let s, status == .connected else { lock.lock(); benchSamples = nil; lock.unlock(); completion("not connected"); return }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            for _ in 0..<count { s.sendPing(); Thread.sleep(forTimeInterval: interval) }
            Thread.sleep(forTimeInterval: 0.5)
            lock.lock(); let v = (benchSamples ?? []).sorted(); let det = benchDetail ?? []; benchSamples = nil; benchDetail = nil; lock.unlock()
            guard !v.isEmpty else { completion("no samples"); return }
            func pct(_ p: Double) -> Double { v[min(v.count - 1, Int(Double(v.count) * p))] }
            // One-way split (clock offset removed using the minimum of each direction, assuming a symmetric best case).
            let up = det.map { Double(Int64(bitPattern: $0.1 &- $0.0)) / 1e6 }      // Mac -> iPad (+ clock offset)
            let down = det.map { Double(Int64(bitPattern: $0.2 &- $0.1)) / 1e6 }    // iPad -> Mac (- clock offset)
            var oneWay = ""
            if let mu = up.min(), let md = down.min() {
                let base = (v.first ?? 0) / 2
                let u = up.map { $0 - mu + base }.sorted(), d = down.map { $0 - md + base }.sorted()
                func q(_ a: [Double], _ p: Double) -> Double { a[min(a.count - 1, Int(Double(a.count) * p))] }
                oneWay = String(format: "\n  Mac->iPad one-way: median %.2f p95 %.2f p99 %.2f max %.2f ms\n  iPad->Mac one-way: median %.2f p95 %.2f p99 %.2f max %.2f ms  (input direction)",
                                q(u, 0.5), q(u, 0.95), q(u, 0.99), u.last!, q(d, 0.5), q(d, 0.95), q(d, 0.99), d.last!)
            }
            completion(String(format: "%@ n=%d/%d min %.2f median %.2f mean %.2f p95 %.2f p99 %.2f max %.2f ms", l.rawValue, v.count, count,
                              v.first!, pct(0.5), v.reduce(0, +) / Double(v.count), pct(0.95), pct(0.99), v.last!) + oneWay)
        }
    }
}
