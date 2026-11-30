import Foundation
import CryptoKit

// Link security for any `MessageTransport` (used for Wi-Fi; USB stays plain because the cable is the trust boundary).
//
// PAIRING (once, user-verified):   commit/reveal ECDH (P-256) + 6-digit comparison code, like Bluetooth Numeric Comparison.
//   client -> server  pairCommit : SHA256(clientPub || nc) , name        (client commits before seeing the server's key)
//   server -> client  pairReply  : serverPub || ns , name
//   client -> server  pairReveal : clientPub || nc                        (server checks the commitment)
//   both derive  psk(32) | id(16)  = HKDF(ECDH, salt = SHA256(transcript))  and the 6-digit code from the transcript.
//   user confirms the codes match on both devices -> pairConfirm (HMAC proof of the key) both ways -> stored in the Keychain.
//   Because of the commitment an active man-in-the-middle can't grind keys to make both codes equal: ~1-in-a-million per attempt.
//
// AUTHENTICATION (every connection):  mutual HMAC challenge with the pairing PSK, fresh session keys via HKDF,
//   then every frame is ChaCha20-Poly1305 sealed with a per-direction key and a strictly increasing counter (replay-proof).

public enum SecureKind {
    static let authInit: UInt8 = 1, authReply: UInt8 = 2, authFinish: UInt8 = 3, reject: UInt8 = 4
    static let pairCommit: UInt8 = 5, pairReply: UInt8 = 6, pairReveal: UInt8 = 7, pairConfirm: UInt8 = 8, pairDone: UInt8 = 9
}

public enum SecureCrypto {
    public static func random(_ n: Int) -> Data { Data((0..<n).map { _ in UInt8.random(in: 0...255) }) }
    public static func hmac(_ key: Data, _ parts: Data...) -> Data {
        var h = HMAC<SHA256>(key: SymmetricKey(data: key)); for p in parts { h.update(data: p) }; return Data(h.finalize())
    }
    public static func hmacValid(_ tag: Data, key: Data, _ parts: Data...) -> Bool {
        var h = HMAC<SHA256>(key: SymmetricKey(data: key)); for p in parts { h.update(data: p) }
        return h.finalize().withUnsafeBytes { a in tag.withUnsafeBytes { b in a.count == b.count && zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0 } }
    }
    public static func sessionKeys(psk: Data, nc: Data, ns: Data) -> (c2s: SymmetricKey, s2c: SymmetricKey) {
        let k = SymmetricKey(data: psk), salt = nc + ns
        return (HKDF<SHA256>.deriveKey(inputKeyMaterial: k, salt: salt, info: Data("PadInput v1 c2s".utf8), outputByteCount: 32),
                HKDF<SHA256>.deriveKey(inputKeyMaterial: k, salt: salt, info: Data("PadInput v1 s2c".utf8), outputByteCount: 32))
    }
    /// Derive (psk, id, 6-digit code) from the pairing exchange.
    public static func pairingSecrets(shared: SharedSecret, transcript: Data) -> (psk: Data, id: Data, code: String) {
        let salt = Data(SHA256.hash(data: transcript))
        let km = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: Data("PadInput pair v1".utf8), outputByteCount: 48)
        let bytes = km.withUnsafeBytes { Data($0) }
        let sasKey = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: Data("PadInput sas v1".utf8), outputByteCount: 4)
        let v = sasKey.withUnsafeBytes { $0.reduce(UInt32(0)) { $0 << 8 | UInt32($1) } } % 1_000_000
        return (bytes.prefix(32), bytes.subdata(in: 32..<48), String(format: "%06d", v))
    }
}

public final class SecureTransport: MessageTransport, @unchecked Sendable {
    public enum Role {
        case client(credential: PairingRecord?)                       // nil credential = start pairing
        case server(store: PairingStore, pairingAllowed: @Sendable () -> Bool)
    }
    public enum Failure: Error, Equatable { case rejected, badProof, timeout, mismatch, closed }

    public var onMessage: ((Message) -> Void)?
    public var onClose: (() -> Void)?
    /// Channel is authenticated and sealed (create the Session here, synchronously).
    public var onReady: (() -> Void)?
    /// Pairing: show this 6-digit code and ask the user whether both devices show the same.
    public var onPairingCode: ((String) -> Void)?
    public var onPaired: ((PairingRecord) -> Void)?
    public var onFailure: ((Failure) -> Void)?

    private let inner: MessageTransport
    private let role: Role
    private let deviceName: String
    private let lock = NSLock()
    private var started = false, closed = false, ready = false
    private var pending = [Message]()
    private var sendKey: SymmetricKey?, recvKey: SymmetricKey?
    private var sendCounter: UInt64 = 0, lastRecv: UInt64?

    // handshake scratch
    private var credential: PairingRecord?
    private var nc = Data(), ns = Data()
    private var authPSK: Data?, authID = Data()
    private var priv = P256.KeyAgreement.PrivateKey()
    private var clientPub = Data(), serverPub = Data(), commitment = Data()
    private var peerName = ""
    private var pairSecrets: (psk: Data, id: Data, code: String)?
    private var transcript = Data()
    private var localConfirmed = false, peerConfirmed = false, finished = false, failureReported = false

    public init(inner: MessageTransport, role: Role, deviceName: String) {
        self.inner = inner; self.role = role; self.deviceName = deviceName
        if case .client(let c) = role { credential = c }
    }

    // MARK: MessageTransport

    public func start() {
        lock.lock(); if started { lock.unlock(); return }; started = true; lock.unlock()
        inner.onMessage = { [weak self] in self?.receive($0) }
        inner.onClose = { [weak self] in self?.innerClosed() }
        inner.start()
        if case .client = role {
            if let c = credential {
                nc = SecureCrypto.random(32); authID = c.id; authPSK = c.psk
                inner.send(.handshake(kind: SecureKind.authInit, payload: [UInt8](c.id + nc)))
            } else {
                nc = SecureCrypto.random(16)
                clientPub = priv.publicKey.x963Representation
                commitment = Data(SHA256.hash(data: clientPub + nc))
                inner.send(.handshake(kind: SecureKind.pairCommit, payload: [UInt8](commitment) + Array(deviceName.utf8)))
            }
        }
        // Unauthenticated connections don't get to linger (pairing waits for a human, so it gets longer).
        DispatchQueue.global().asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self else { return }
            lock.lock(); let busy = ready || pairSecrets != nil || closed; lock.unlock()
            if !busy { fail(.timeout) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 150) { [weak self] in
            guard let self else { return }
            lock.lock(); let done = ready || finished || closed; lock.unlock()
            if !done { fail(.timeout) }
        }
    }

    public func send(_ m: Message) {
        lock.lock()
        guard ready, let key = sendKey else {
            if pending.count < 64 { pending.append(m) }
            lock.unlock(); return
        }
        let counter = sendCounter; sendCounter += 1
        lock.unlock()
        inner.send(.sealed(Self.seal(m, key: key, counter: counter)))
    }

    public func close() { inner.close() }

    // MARK: Sealing

    static func nonce(_ counter: UInt64) -> ChaChaPoly.Nonce {
        var n = Data(count: 4); for s in stride(from: 56, through: 0, by: -8) { n.append(UInt8((counter >> UInt64(s)) & 0xff)) }
        return try! ChaChaPoly.Nonce(data: n)
    }
    static func seal(_ m: Message, key: SymmetricKey, counter: UInt64) -> [UInt8] {
        let box = try! ChaChaPoly.seal(Data(m.encoded()), using: key, nonce: nonce(counter))
        var out = [UInt8](); out.putBE(counter)
        out.append(contentsOf: box.ciphertext); out.append(contentsOf: box.tag)
        return out
    }
    static func open(_ blob: [UInt8], key: SymmetricKey) -> (Message, UInt64)? {
        guard blob.count > 8 + 16 else { return nil }
        var counter: UInt64 = 0; for b in blob[0..<8] { counter = counter << 8 | UInt64(b) }
        let ct = Data(blob[8..<(blob.count - 16)]), tag = Data(blob[(blob.count - 16)...])
        guard let box = try? ChaChaPoly.SealedBox(nonce: nonce(counter), ciphertext: ct, tag: tag),
              let plain = try? ChaChaPoly.open(box, using: key) else { return nil }
        var d = FrameDecoder()
        guard let m = (try? d.feed([UInt8](plain)))?.first else { return nil }
        return (m, counter)
    }

    // MARK: Receive

    private func receive(_ m: Message) {
        switch m {
        case .sealed(let blob):
            lock.lock(); let key = recvKey, isReady = ready, last = lastRecv; lock.unlock()
            guard isReady, let key, let (msg, counter) = Self.open(blob, key: key), last == nil || counter > last! else { fail(.badProof); return }
            lock.lock(); lastRecv = counter; lock.unlock()
            onMessage?(msg)
        case .handshake(let kind, let payload):
            lock.lock(); let isReady = ready; lock.unlock()
            if isReady { fail(.badProof); return }
            handshake(kind, Data(payload))
        default:
            fail(.badProof)      // nothing else may flow unencrypted
        }
    }

    private func handshake(_ kind: UInt8, _ p: Data) {
        switch (role, kind) {
        // ---- authentication
        case (.server(let store, _), SecureKind.authInit):
            guard p.count == 16 + 32, let rec = store.record(id: p.prefix(16)) else { reject(); return }
            authID = p.prefix(16); nc = p.suffix(32); ns = SecureCrypto.random(32); authPSK = rec.psk; peerName = rec.peerName
            let tag = SecureCrypto.hmac(rec.psk, Data("S".utf8), authID, nc, ns)
            inner.send(.handshake(kind: SecureKind.authReply, payload: [UInt8](ns + tag)))
        case (.client, SecureKind.authReply):
            guard let psk = authPSK, p.count == 32 + 32 else { fail(.badProof); return }
            ns = p.prefix(32)
            guard SecureCrypto.hmacValid(p.suffix(32), key: psk, Data("S".utf8), authID, nc, ns) else { fail(.badProof); return }
            inner.send(.handshake(kind: SecureKind.authFinish, payload: [UInt8](SecureCrypto.hmac(psk, Data("C".utf8), authID, nc, ns))))
            becomeReady(psk: psk, isClient: true)
        case (.server, SecureKind.authFinish):
            guard let psk = authPSK, SecureCrypto.hmacValid(p, key: psk, Data("C".utf8), authID, nc, ns) else { fail(.badProof); return }
            becomeReady(psk: psk, isClient: false)

        // ---- pairing
        case (.server(_, let allowed), SecureKind.pairCommit):
            guard allowed(), p.count > 32 else { reject(); return }
            commitment = p.prefix(32); peerName = String(decoding: p.dropFirst(32), as: UTF8.self)
            ns = SecureCrypto.random(16); serverPub = priv.publicKey.x963Representation
            inner.send(.handshake(kind: SecureKind.pairReply, payload: [UInt8](serverPub + ns) + Array(deviceName.utf8)))
        case (.client, SecureKind.pairReply):
            guard p.count > 65 + 16 else { fail(.badProof); return }
            serverPub = p.prefix(65); ns = p.subdata(in: 65..<81); peerName = String(decoding: p.dropFirst(81), as: UTF8.self)
            inner.send(.handshake(kind: SecureKind.pairReveal, payload: [UInt8](clientPub + nc)))
            derivePairing()
        case (.server, SecureKind.pairReveal):
            guard p.count == 65 + 16 else { fail(.badProof); return }
            clientPub = p.prefix(65); nc = p.suffix(16)
            guard Data(SHA256.hash(data: clientPub + nc)) == commitment else { fail(.badProof); return }
            derivePairing()
        case (_, SecureKind.pairConfirm):
            lock.lock(); let s = pairSecrets; lock.unlock()
            guard let s else { fail(.badProof); return }
            let theirs = (isClient ? "S" : "C")
            guard SecureCrypto.hmacValid(p, key: s.psk, Data("confirm \(theirs)".utf8), transcript) else { fail(.mismatch); return }
            lock.lock(); peerConfirmed = true; lock.unlock()
            finishPairingIfReady()
        case (_, SecureKind.pairDone):
            break
        case (_, SecureKind.reject):
            fail(.rejected)
        default:
            fail(.badProof)
        }
    }

    private var isClient: Bool { if case .client = role { return true }; return false }

    private func derivePairing() {
        guard let peerKey = try? P256.KeyAgreement.PublicKey(x963Representation: isClient ? serverPub : clientPub),
              let shared = try? priv.sharedSecretFromKeyAgreement(with: peerKey) else { fail(.badProof); return }
        transcript = clientPub + nc + serverPub + ns
        let s = SecureCrypto.pairingSecrets(shared: shared, transcript: transcript)
        lock.lock(); pairSecrets = s; lock.unlock()
        onPairingCode?(s.code)
    }

    /// The user compared the codes. `ok == false` aborts.
    public func confirmPairing(_ ok: Bool) {
        lock.lock(); let s = pairSecrets; lock.unlock()
        guard ok, let s else { inner.send(.handshake(kind: SecureKind.reject, payload: [])); fail(.rejected); return }
        let mine = isClient ? "C" : "S"
        inner.send(.handshake(kind: SecureKind.pairConfirm, payload: [UInt8](SecureCrypto.hmac(s.psk, Data("confirm \(mine)".utf8), transcript))))
        lock.lock(); localConfirmed = true; lock.unlock()
        finishPairingIfReady()
    }

    private func finishPairingIfReady() {
        lock.lock()
        guard localConfirmed, peerConfirmed, !finished, let s = pairSecrets else { lock.unlock(); return }
        finished = true; lock.unlock()
        onPaired?(PairingRecord(id: s.id, psk: s.psk, peerName: peerName))
        inner.send(.handshake(kind: SecureKind.pairDone, payload: []))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.inner.close() }
    }

    private func becomeReady(psk: Data, isClient: Bool) {
        let k = SecureCrypto.sessionKeys(psk: psk, nc: nc, ns: ns)
        lock.lock()
        sendKey = isClient ? k.c2s : k.s2c; recvKey = isClient ? k.s2c : k.c2s
        ready = true
        let queued = pending; pending.removeAll()
        lock.unlock()
        onReady?()                       // the owner creates its Session here, before the next frame is processed
        queued.forEach(send)
    }

    private func reject() {
        inner.send(.handshake(kind: SecureKind.reject, payload: []))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.fail(.rejected) }   // let the reject frame flush
    }

    private func fail(_ f: Failure) {
        lock.lock(); let report = !closed && !failureReported; if report { failureReported = true }; lock.unlock()
        if report { onFailure?(f) }
        inner.close()
    }

    private func innerClosed() {
        lock.lock(); let was = closed; closed = true
        let unfinished = !ready && !finished && !failureReported; if unfinished { failureReported = true }; lock.unlock()
        if !was { if unfinished { onFailure?(.closed) }; onClose?() }
    }
}
