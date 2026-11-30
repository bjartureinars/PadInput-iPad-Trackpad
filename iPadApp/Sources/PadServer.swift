import Foundation
import Network
import UIKit
import Observation
import PadInputKit

enum LinkKind: String { case usb = "USB", wifi = "Wi-Fi" }

enum PairingUIState: Equatable {
    case off
    case waiting
    case confirm(code: String)
    case paired(name: String)
    case failed(String)
}

@MainActor @Observable
final class PadServer {
    enum Status { case starting, waiting, connected }
    private(set) var status: Status = .starting
    private(set) var latency: LatencySnapshot?
    private(set) var link: LinkKind = .usb
    /// Increments on every new Mac connection (the Mac releases all input then).
    private(set) var generation = 0
    /// True while the Mac reports a held drag (hold-to-grab / press-harder); drives the on-screen cue.
    private(set) var grabbed = false
    private(set) var pairingState: PairingUIState = .off
    private(set) var pairings: [PairingRecord] = []
    var keyboardIso = true { didSet { if status == .connected { session?.send(.keyboardType(iso: keyboardIso)) } } }
    var tuning = Tuning() { didSet { if status == .connected { session?.send(.tuning(tuning)) } } }
    var wifiEnabled = false { didSet { if wifiEnabled != oldValue { wifiEnabled ? startWifi() : stopWifi() } } }

    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var wifiListener: NWListener?
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var handshake: SecureTransport?
    @ObservationIgnored private var pairingTask: Task<Void, Never>?
    @ObservationIgnored private let queue = DispatchQueue(label: "PadInput.net", qos: .userInteractive)
    @ObservationIgnored private let store = KeychainPairingStore(service: "com.padinput.PadInput.pairings")
    @ObservationIgnored private let pairingFlag = PairingFlag()
    private final class PairingFlag: @unchecked Sendable {
        private let l = NSLock(); private var v = false
        var on: Bool { get { l.lock(); defer { l.unlock() }; return v } set { l.lock(); v = newValue; l.unlock() } }
    }

    init() { refreshPairings() }

    func refreshPairings() { pairings = store.all().sorted { $0.peerName < $1.peerName } }
    func forget(_ r: PairingRecord) { store.remove(id: r.id); refreshPairings() }
    func forgetAll() { store.removeAll(); refreshPairings() }

    // MARK: USB (loopback only; reached through usbmuxd)

    func start() {
        if listener == nil { startUSB() }
        if wifiEnabled && wifiListener == nil { startWifi() }
    }

    private func startUSB() {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        let params = NWParameters(tls: nil, tcp: tcp)
        params.allowLocalEndpointReuse = true
        let port = NWEndpoint.Port(rawValue: WireConstants.defaultPort)!
        // Loopback only: the Mac reaches this through usbmuxd, never over the network.
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        guard let l = try? NWListener(using: params) else { retryStart(); return }
        l.stateUpdateHandler = { [weak self] s in
            Task { @MainActor in
                guard let self else { return }
                switch s {
                case .ready: if self.status == .starting { self.status = .waiting }
                case .failed, .cancelled: self.listener = nil; self.retryStart()
                default: break
                }
            }
        }
        l.newConnectionHandler = { [weak self] c in Task { @MainActor in self?.acceptUSB(c) } }
        listener = l
        l.start(queue: queue)
    }

    private func retryStart() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            self.listener?.cancel(); self.listener = nil
            self.startUSB()
        }
    }

    private func acceptUSB(_ c: NWConnection) {
        let transport = NWConnectionTransport(connection: c, queue: queue)
        let s = makeSession(transport, kind: .usb)
        adopt(s, kind: .usb)
        s.start()
    }

    // MARK: Wi-Fi (Bonjour + authenticated, encrypted channel)

    private var deviceName: String { UIDevice.current.name }

    private func startWifi() {
        guard wifiListener == nil else { return }
        guard let l = try? NWListener(using: WifiConstants.parameters()) else { return }
        l.service = bonjourService()
        l.stateUpdateHandler = { [weak self] s in
            if case .failed = s { Task { @MainActor in self?.wifiListener = nil; try? await Task.sleep(for: .seconds(2)); if self?.wifiEnabled == true { self?.startWifi() } } }
        }
        l.newConnectionHandler = { [weak self] c in Task { @MainActor in self?.acceptWifi(c) } }
        wifiListener = l
        l.start(queue: queue)
    }

    private func stopWifi() {
        wifiListener?.cancel(); wifiListener = nil
        handshake?.close(); handshake = nil
        cancelPairing()
        if link == .wifi { session?.close() }
    }

    private func bonjourService() -> NWListener.Service {
        NWListener.Service(name: nil, type: WifiConstants.serviceType, domain: nil,
                           txtRecord: NWTXTRecord([WifiConstants.txtVersion: "1", WifiConstants.txtPairing: pairingFlag.on ? "1" : "0"]))
    }

    private func acceptWifi(_ c: NWConnection) {
        handshake?.close()                                   // only one unauthenticated connection at a time
        let t = NWConnectionTransport(connection: c, queue: queue)
        let flag = pairingFlag
        let sec = SecureTransport(inner: t, role: .server(store: store, pairingAllowed: { flag.on }), deviceName: deviceName)
        handshake = sec
        sec.onReady = { [weak self, weak sec] in
            guard let self, let sec else { return }
            // Runs on the receive thread before the next frame, so the peer's first message can't be missed.
            let s = self.makeSession(sec, kind: .wifi)
            Task { @MainActor in self.adopt(s, kind: .wifi) }
            s.start()
        }
        sec.onPairingCode = { [weak self] code in Task { @MainActor in self?.pairingState = .confirm(code: code) } }
        sec.onPaired = { [weak self] rec in
            self?.store.save(rec)
            Task { @MainActor in self?.refreshPairings(); self?.pairingState = .paired(name: rec.peerName); self?.endPairingMode(keepState: true) }
        }
        sec.onFailure = { [weak self] f in
            Task { @MainActor in
                guard let self else { return }
                if case .confirm = self.pairingState { self.pairingState = .failed(f == .rejected ? "Pairing cancelled." : "Pairing failed.") }
            }
        }
        sec.start()
    }

    func startPairing() {
        guard wifiEnabled else { return }
        pairingFlag.on = true
        pairingState = .waiting
        wifiListener?.service = bonjourService()
        pairingTask?.cancel()
        pairingTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(120))
            if !Task.isCancelled, self.pairingState == .waiting { self.cancelPairing() }
        }
    }

    func confirmPairing(_ ok: Bool) { handshake?.confirmPairing(ok); if !ok { pairingState = .off; endPairingMode(keepState: true) } }

    func cancelPairing() {
        pairingState = .off
        endPairingMode(keepState: true)
    }

    private func endPairingMode(keepState: Bool) {
        pairingFlag.on = false
        pairingTask?.cancel()
        wifiListener?.service = bonjourService()
    }

    // MARK: Sessions

    private nonisolated func makeSession(_ transport: MessageTransport, kind: LinkKind) -> Session {
        let s = Session(transport: transport, role: .ipad, timeout: kind == .wifi ? 5.0 : 3.5)
        s.onState = { [weak self, weak s] st in
            Task { @MainActor in
                guard let self, let s, self.session === s else { return }
                switch st {
                case .connected:
                    self.status = .connected; self.link = kind; self.generation += 1
                    self.sendSurface(); s.send(.keyboardType(iso: self.keyboardIso)); s.send(.tuning(self.tuning))
                case .closed: self.status = .waiting; self.latency = nil; self.session = nil; self.grabbed = false
                case .connecting: break
                }
            }
        }
        s.onKeyboard = { [weak self, weak s] m in
            if case .grab(let on) = m { Task { @MainActor in if let self, let s, self.session === s { self.grabbed = on } } }
        }
        s.onLatency = { [weak self, weak s] snap in
            Task { @MainActor in if let self, let s, self.session === s { self.latency = snap } }
        }
        return s
    }

    private func adopt(_ s: Session, kind: LinkKind) {
        // USB wins: a connected cable session is never displaced by Wi-Fi (pairing itself is still allowed while on USB).
        if kind == .wifi, status == .connected, link == .usb { s.close(); return }
        if let old = session, old !== s { old.close() }
        session = s
        link = kind
    }

    private var surface: CGSize = .zero
    func updateSurface(_ size: CGSize) { surface = size; sendSurface() }
    private func sendSurface() {
        guard surface.width > 0, let session, status == .connected else { return }
        session.send(.surface(width: Float(surface.width), height: Float(surface.height)))
    }

    func send(_ m: Message) {
        guard status == .connected, let session else { return }
        session.send(m)
    }

    /// Called on the main thread straight from touch handlers; no queue hop.
    func sendTouches(_ samples: [TouchSample]) {
        guard status == .connected, let session else { return }
        session.send(.touches(samples))
    }
}
