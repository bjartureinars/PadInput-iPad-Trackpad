import XCTest
@testable import PadInputKit

/// In-memory transport pair; `tap` lets a test play man-in-the-middle.
final class LoopTransport: MessageTransport, @unchecked Sendable {
    var onMessage: ((Message) -> Void)?
    var onClose: (() -> Void)?
    weak var peer: LoopTransport?
    var tamper: ((Message) -> Message?)?
    private let q = DispatchQueue(label: "loop")
    private var closed = false
    func start() {}
    func send(_ m: Message) {
        guard let out = tamper?(m) ?? (tamper == nil ? m : nil) else { return }
        // round-trip through the wire format like a real transport
        var d = FrameDecoder(); let msgs = (try? d.feed(out.encoded())) ?? []
        peer?.q.async { [weak peer] in msgs.forEach { peer?.onMessage?($0) } }
    }
    func close() {
        q.async { [self] in
            guard !closed else { return }; closed = true; onClose?()
            peer?.q.async { [weak peer] in if let p = peer, !p.closed { p.closed = true; p.onClose?() } }
        }
    }
    static func pair() -> (LoopTransport, LoopTransport) { let a = LoopTransport(), b = LoopTransport(); a.peer = b; b.peer = a; return (a, b) }
}

final class SecureTransportTests: XCTestCase {
    func record() -> PairingRecord { PairingRecord(id: SecureCrypto.random(16), psk: SecureCrypto.random(32), peerName: "Mac") }

    func makePair(store: PairingStore, cred: PairingRecord?, pairing: Bool = false) -> (client: SecureTransport, server: SecureTransport, c: LoopTransport, s: LoopTransport) {
        let (a, b) = LoopTransport.pair()
        let client = SecureTransport(inner: a, role: .client(credential: cred), deviceName: "MacBook")
        let server = SecureTransport(inner: b, role: .server(store: store, pairingAllowed: { pairing }), deviceName: "iPad")
        return (client, server, a, b)
    }

    func testAuthenticatedChannelSealsAndDelivers() {
        let rec = record(), store = MemoryPairingStore(); store.save(rec)
        let (c, s, a, b) = makePair(store: store, cred: rec)
        let ready = expectation(description: "ready"); ready.expectedFulfillmentCount = 2
        let got = expectation(description: "got touches")
        var seenOnWire = [Message]()
        a.tamper = { seenOnWire.append($0); return $0 }
        c.onReady = { ready.fulfill() }; s.onReady = { ready.fulfill() }
        s.onMessage = { if case .touches(let t) = $0, t.count == 1 { got.fulfill() } }
        s.start(); c.start()
        wait(for: [ready], timeout: 3)
        c.send(.touches([TouchSample(id: 1, phase: .moved, x: 3, y: 4, timestamp: 5)]))
        wait(for: [got], timeout: 3)
        // after the handshake nothing but sealed frames crosses the wire
        let after = seenOnWire.drop { if case .handshake = $0 { return true }; return false }
        XCTAssertFalse(after.isEmpty)
        XCTAssertTrue(after.allSatisfy { if case .sealed = $0 { return true }; return false })
        _ = b
    }

    func testWrongKeyIsRejected() {
        let good = record(), store = MemoryPairingStore(); store.save(good)
        var bad = good; bad.psk = SecureCrypto.random(32)
        let (c, s, _, _) = makePair(store: store, cred: bad)
        let fail = expectation(description: "fail")
        c.onFailure = { _ in fail.fulfill() }
        s.onReady = { XCTFail("must not become ready") }; c.onReady = { XCTFail("must not become ready") }
        s.start(); c.start(); wait(for: [fail], timeout: 3)
    }

    func testUnknownIdentityIsRejected() {
        let (c, s, _, _) = makePair(store: MemoryPairingStore(), cred: record())
        let fail = expectation(description: "rejected")
        c.onFailure = { if $0 == .rejected { fail.fulfill() } }
        s.start(); c.start(); wait(for: [fail], timeout: 3)
    }

    func testTamperedAndReplayedFramesAreDropped() {
        let rec = record(), store = MemoryPairingStore(); store.save(rec)
        let (c, s, a, _) = makePair(store: store, cred: rec)
        let ready = expectation(description: "ready"); ready.expectedFulfillmentCount = 2
        c.onReady = { ready.fulfill() }; s.onReady = { ready.fulfill() }
        var count = 0
        s.onMessage = { _ in count += 1 }
        var last: Message?
        a.tamper = { m in last = m; return m }
        s.start(); c.start(); wait(for: [ready], timeout: 3)
        c.send(.ping(seq: 1, sentNanos: 1))
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(count, 1)
        // replay the same sealed frame: server must reject and close
        let closed = expectation(description: "closed on replay")
        s.onClose = { closed.fulfill() }
        a.tamper = nil
        a.send(last!)
        wait(for: [closed], timeout: 3)
        XCTAssertEqual(count, 1)
    }

    func testPairingProducesMatchingCodesAndKeys() {
        let (c, s, _, _) = makePair(store: MemoryPairingStore(), cred: nil, pairing: true)
        let codes = expectation(description: "codes"); codes.expectedFulfillmentCount = 2
        var cc = "", sc = ""
        c.onPairingCode = { cc = $0; codes.fulfill() }; s.onPairingCode = { sc = $0; codes.fulfill() }
        var cr: PairingRecord?, sr: PairingRecord?
        let paired = expectation(description: "paired"); paired.expectedFulfillmentCount = 2
        c.onPaired = { cr = $0; paired.fulfill() }; s.onPaired = { sr = $0; paired.fulfill() }
        s.start(); c.start()
        wait(for: [codes], timeout: 3)
        XCTAssertEqual(cc, sc); XCTAssertEqual(cc.count, 6)
        c.confirmPairing(true); s.confirmPairing(true)
        wait(for: [paired], timeout: 3)
        XCTAssertEqual(cr?.id, sr?.id); XCTAssertEqual(cr?.psk, sr?.psk)
        XCTAssertEqual(cr?.psk.count, 32); XCTAssertEqual(cr?.peerName, "iPad"); XCTAssertEqual(sr?.peerName, "MacBook")
    }

    func testPairingRefusedWhenNotInPairingMode() {
        let (c, s, _, _) = makePair(store: MemoryPairingStore(), cred: nil, pairing: false)
        let fail = expectation(description: "rejected")
        c.onFailure = { if $0 == .rejected { fail.fulfill() } }
        s.start(); c.start(); wait(for: [fail], timeout: 3)
    }

    func testUserRejectingCodeAborts() {
        let (c, s, _, _) = makePair(store: MemoryPairingStore(), cred: nil, pairing: true)
        let codes = expectation(description: "codes"); codes.expectedFulfillmentCount = 2
        c.onPairingCode = { _ in codes.fulfill() }; s.onPairingCode = { _ in codes.fulfill() }
        s.onPaired = { _ in XCTFail("must not pair") }; c.onPaired = { _ in XCTFail("must not pair") }
        let fail = expectation(description: "failed")
        s.onFailure = { _ in fail.fulfill() }
        s.start(); c.start(); wait(for: [codes], timeout: 3)
        c.confirmPairing(false)
        wait(for: [fail], timeout: 3)
    }

    /// Man-in-the-middle: attacker runs two independent pairings. The two users' codes must differ.
    func testMitmShowsDifferentCodes() {
        let (clientSide, mitmFacingClient) = LoopTransport.pair()
        let (mitmFacingServer, serverSide) = LoopTransport.pair()
        let client = SecureTransport(inner: clientSide, role: .client(credential: nil), deviceName: "Mac")
        let server = SecureTransport(inner: serverSide, role: .server(store: MemoryPairingStore(), pairingAllowed: { true }), deviceName: "iPad")
        // attacker terminates both legs with its own pairing endpoints
        let mitmServer = SecureTransport(inner: mitmFacingClient, role: .server(store: MemoryPairingStore(), pairingAllowed: { true }), deviceName: "evil")
        let mitmClient = SecureTransport(inner: mitmFacingServer, role: .client(credential: nil), deviceName: "evil")
        let codes = expectation(description: "codes"); codes.expectedFulfillmentCount = 2
        var cc = "", sc = ""
        client.onPairingCode = { cc = $0; codes.fulfill() }; server.onPairingCode = { sc = $0; codes.fulfill() }
        mitmServer.start(); server.start(); mitmClient.start(); client.start()
        wait(for: [codes], timeout: 3)
        XCTAssertNotEqual(cc, sc)           // 1-in-a-million flake by design
    }

    func testPairingStoreKeychainRoundTrip() {
        let store = KeychainPairingStore(service: "PadInputTests.\(UUID().uuidString)")
        let r = record(); store.save(r)
        XCTAssertEqual(store.record(id: r.id), PairingRecord(id: r.id, psk: r.psk, peerName: "Mac"))
        store.remove(id: r.id); XCTAssertNil(store.record(id: r.id))
    }

    func testTuningAndHandshakeWire() throws {
        var t = Tuning(); t.pointerSpeed = 1.7; t.scrollDirection = 2; t.swipes = false; t.holdToGrab = false; t.holdDelay = 0.6; t.pressToGrab = true
        let msgs: [Message] = [.tuning(t), .handshake(kind: 5, payload: [1, 2, 3]), .sealed([9, 8, 7, 6]), .grab(on: true), .grab(on: false), .text("Þetta er próf: æ ö ð — ok"),
                               .touches([TouchSample(id: 3, phase: .moved, x: 1, y: 2, timestamp: 3, radius: 11.5)])]
        var d = FrameDecoder(); var out = [Message]()
        for m in msgs { out += try d.feed(m.encoded()) }
        XCTAssertEqual(out, msgs)
        XCTAssertEqual(PointerCurve.default.scaled(strength: 0).gain(forSpeed: 1500), 1)
        XCTAssertGreaterThan(PointerCurve.default.scaled(strength: 2).gain(forSpeed: 1500), PointerCurve.default.gain(forSpeed: 1500))
    }
}
