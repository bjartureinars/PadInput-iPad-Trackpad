import XCTest
import Network
@testable import PadInputKit

/// Real TCP sockets on loopback: pairing, then authenticated + encrypted Session with ping/pong.
final class WifiIntegrationTests: XCTestCase {
    func listener() throws -> (NWListener, UInt16) {
        let l = try NWListener(using: WifiConstants.parameters(), on: .any)
        let ready = expectation(description: "listening")
        l.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        l.newConnectionHandler = { _ in }
        l.start(queue: .global())
        wait(for: [ready], timeout: 3)
        return (l, l.port!.rawValue)
    }

    func connect(_ port: UInt16) -> NWConnectionTransport? {
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: WifiConstants.parameters())
        let sem = DispatchSemaphore(value: 0)
        c.stateUpdateHandler = { if case .ready = $0 { sem.signal() } }
        c.start(queue: .global())
        guard sem.wait(timeout: .now() + 3) == .success else { return nil }
        return NWConnectionTransport(connection: c)
    }

    func testPairThenEncryptedSessionAndLatency() throws {
        let serverStore = MemoryPairingStore(), clientStore = MemoryPairingStore()
        let (l, port) = try listener()
        defer { l.cancel() }
        var pairingOn = true
        let flagLock = NSLock()
        var serverSec: SecureTransport?
        var serverSessions = [Session]()
        l.newConnectionHandler = { conn in
            let t = NWConnectionTransport(connection: conn)
            let sec = SecureTransport(inner: t, role: .server(store: serverStore, pairingAllowed: { flagLock.lock(); defer { flagLock.unlock() }; return pairingOn }), deviceName: "iPad")
            serverSec = sec
            sec.onPairingCode = { _ in sec.confirmPairing(true) }
            sec.onPaired = { serverStore.save($0) }
            sec.onReady = { let s = Session(transport: sec, role: .ipad); serverSessions.append(s); s.start() }
            sec.start()
        }

        // 1) pairing
        let paired = expectation(description: "paired")
        let t1 = try XCTUnwrap(connect(port))
        let pc = SecureTransport(inner: t1, role: .client(credential: nil), deviceName: "Mac")
        pc.onPairingCode = { _ in pc.confirmPairing(true) }
        pc.onPaired = { clientStore.save($0); paired.fulfill() }
        pc.start()
        wait(for: [paired], timeout: 5)
        XCTAssertEqual(clientStore.all().count, 1); XCTAssertEqual(serverStore.all().count, 1)
        XCTAssertEqual(clientStore.all().first?.psk, serverStore.all().first?.psk)
        flagLock.lock(); pairingOn = false; flagLock.unlock()

        // 2) pairing mode off: a new pairing attempt is refused
        let t2 = try XCTUnwrap(connect(port))
        let refused = expectation(description: "refused")
        let pc2 = SecureTransport(inner: t2, role: .client(credential: nil), deviceName: "Intruder")
        pc2.onFailure = { if $0 == .rejected { refused.fulfill() } }
        pc2.start(); wait(for: [refused], timeout: 5)

        // 3) authenticated session, measure round trips through the encrypted channel
        let t3 = try XCTUnwrap(connect(port))
        let sec = SecureTransport(inner: t3, role: .client(credential: clientStore.all().first), deviceName: "Mac")
        let connected = expectation(description: "connected")
        var session: Session?
        var rtts = [Double]()
        let rl = NSLock()
        sec.onReady = {
            let s = Session(transport: sec, role: .mac)
            s.onState = { if $0 == .connected { connected.fulfill() } }
            s.onPong = { rl.lock(); rtts.append($0); rl.unlock() }
            session = s; s.start()
        }
        sec.start()
        wait(for: [connected], timeout: 5)
        for _ in 0..<500 { session?.sendPing(); usleep(2000) }
        Thread.sleep(forTimeInterval: 0.3)
        rl.lock(); let v = rtts.sorted(); rl.unlock()
        XCTAssertGreaterThan(v.count, 450)
        print(String(format: "ENCRYPTED LOOPBACK RTT n=%d median %.3f ms p95 %.3f ms", v.count, v[v.count / 2], v[Int(Double(v.count) * 0.95)]))
        XCTAssertLessThan(v[v.count / 2], 3)
        session?.close(); _ = serverSec
    }
}
