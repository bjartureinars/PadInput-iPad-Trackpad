import Foundation
import Network

public enum WifiConstants {
    public static let serviceType = "_padinput._tcp"
    public static let txtVersion = "v", txtPairing = "p"
    /// `peerToPeer` allows the direct AWDL/llw path (works without a router, but adds latency and jitter).
    public static func parameters(peerToPeer: Bool = true) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        let p = NWParameters(tls: nil, tcp: tcp)
        p.includePeerToPeer = peerToPeer
        p.serviceClass = .interactiveVideo       // low-latency traffic class
        return p
    }
}

/// `MessageTransport` over a Network.framework TCP connection (no-delay, no batching).
public final class NWConnectionTransport: MessageTransport, @unchecked Sendable {
    public var onMessage: ((Message) -> Void)?
    public var onClose: (() -> Void)?
    public let connection: NWConnection
    private let queue: DispatchQueue
    private var decoder = FrameDecoder()
    private let lock = NSLock()
    private var finished = false

    public init(connection: NWConnection, queue: DispatchQueue = DispatchQueue(label: "PadInput.net", qos: .userInteractive)) {
        self.connection = connection; self.queue = queue
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] s in
            switch s { case .failed, .cancelled: self?.finish(); default: break }
        }
        if connection.state == .setup { connection.start(queue: queue) }
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                do { for m in try decoder.feed([UInt8](data)) { onMessage?(m) } }
                catch { connection.cancel(); finish(); return }
            }
            if complete || error != nil { connection.cancel(); finish(); return }
            receive()
        }
    }

    public func send(_ message: Message) { connection.send(content: Data(message.encoded()), completion: .idempotent) }
    public func close() { connection.cancel() }

    private func finish() {
        lock.lock(); let was = finished; finished = true; lock.unlock()
        if !was { onClose?() }
    }
}

public struct WifiPeer: Equatable, Sendable {
    public var name: String
    public var endpoint: NWEndpoint
    public var pairingMode: Bool
}

/// Bonjour discovery of iPads running PadInput.
public final class WifiBrowser: @unchecked Sendable {
    public var onChange: (([WifiPeer]) -> Void)?
    private var browser: NWBrowser?
    /// false = infrastructure Wi-Fi only (low jitter); true = also direct peer-to-peer.
    public var peerToPeer = false
    private let lock = NSLock()
    private var _peers = [WifiPeer]()
    public init() {}

    public var peers: [WifiPeer] { lock.lock(); defer { lock.unlock() }; return _peers }

    public func start() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: WifiConstants.serviceType, domain: nil), using: WifiConstants.parameters(peerToPeer: peerToPeer))
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let peers: [WifiPeer] = results.compactMap { r in
                guard case let .service(name, _, _, _) = r.endpoint else { return nil }
                var pairing = false
                if case .bonjour(let txt) = r.metadata { pairing = txt[WifiConstants.txtPairing] == "1" }
                return WifiPeer(name: name, endpoint: r.endpoint, pairingMode: pairing)
            }.sorted { $0.name < $1.name }
            guard let self else { return }
            lock.lock(); _peers = peers; lock.unlock()
            onChange?(peers)
        }
        b.stateUpdateHandler = { [weak self] s in
            if case .failed = s { self?.stop(); DispatchQueue.global().asyncAfter(deadline: .now() + 2) { self?.start() } }
        }
        browser = b
        b.start(queue: DispatchQueue(label: "PadInput.browse"))
    }

    public func stop() {
        browser?.cancel(); browser = nil
        lock.lock(); _peers = []; lock.unlock()
    }

    /// Opens a TCP connection to `peer`, waiting up to `timeout` for it to become ready.
    public static func connect(to peer: WifiPeer, peerToPeer: Bool = false, timeout: TimeInterval = 4) -> NWConnectionTransport? {
        let c = NWConnection(to: peer.endpoint, using: WifiConstants.parameters(peerToPeer: peerToPeer))
        let sem = DispatchSemaphore(value: 0)
        let box = ReadyBox()
        c.stateUpdateHandler = { s in
            switch s {
            case .ready: box.ok = true; sem.signal()
            case .failed, .cancelled: sem.signal()
            default: break
            }
        }
        c.start(queue: DispatchQueue(label: "PadInput.net", qos: .userInteractive))
        if sem.wait(timeout: .now() + timeout) == .timedOut || !box.ok { c.cancel(); return nil }
        return NWConnectionTransport(connection: c)
    }
    private final class ReadyBox: @unchecked Sendable { var ok = false }
}
