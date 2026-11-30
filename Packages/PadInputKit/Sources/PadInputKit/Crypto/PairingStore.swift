import Foundation
import Security

/// A long-term pairing between one iPad and one Mac.
public struct PairingRecord: Equatable, Sendable {
    public var id: Data          // 16 bytes, public identifier
    public var psk: Data         // 32 bytes, secret
    public var peerName: String
    public init(id: Data, psk: Data, peerName: String) { self.id = id; self.psk = psk; self.peerName = peerName }
}

public protocol PairingStore: AnyObject, Sendable {
    func all() -> [PairingRecord]
    func record(id: Data) -> PairingRecord?
    func save(_ r: PairingRecord)
    func remove(id: Data)
    func removeAll()
}

public final class MemoryPairingStore: PairingStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Data: PairingRecord] = [:]
    public init() {}
    public func all() -> [PairingRecord] { lock.lock(); defer { lock.unlock() }; return Array(items.values) }
    public func record(id: Data) -> PairingRecord? { lock.lock(); defer { lock.unlock() }; return items[id] }
    public func save(_ r: PairingRecord) { lock.lock(); items[r.id] = r; lock.unlock() }
    public func remove(id: Data) { lock.lock(); items[id] = nil; lock.unlock() }
    public func removeAll() { lock.lock(); items.removeAll(); lock.unlock() }
}

/// Pairings in the Keychain (generic passwords). The PSK is the secret; the peer name rides in the label.
public final class KeychainPairingStore: PairingStore, @unchecked Sendable {
    private let service: String
    public init(service: String) { self.service = service }

    private func base(_ id: Data? = nil) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if let id { q[kSecAttrAccount as String] = id.map { String(format: "%02x", $0) }.joined() }
        return q
    }

    public func all() -> [PairingRecord] {
        // macOS cannot return secret data for several items at once: list attributes first, then fetch each secret.
        var q = base(); q[kSecReturnAttributes as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitAll
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let rows = out as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let acct = row[kSecAttrAccount as String] as? String, let id = Self.hex(acct) else { return nil }
            var d = base(id); d[kSecReturnData as String] = true; d[kSecMatchLimit as String] = kSecMatchLimitOne
            var secret: CFTypeRef?
            guard SecItemCopyMatching(d as CFDictionary, &secret) == errSecSuccess, let psk = secret as? Data else { return nil }
            return PairingRecord(id: id, psk: psk, peerName: (row[kSecAttrLabel as String] as? String) ?? "")
        }
    }
    public func record(id: Data) -> PairingRecord? { all().first { $0.id == id } }

    public func save(_ r: PairingRecord) {
        remove(id: r.id)
        var q = base(r.id)
        q[kSecValueData as String] = r.psk; q[kSecAttrLabel as String] = r.peerName
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(q as CFDictionary, nil)
    }
    public func remove(id: Data) { SecItemDelete(base(id) as CFDictionary) }
    public func removeAll() { SecItemDelete(base() as CFDictionary) }

    private static func hex(_ s: String) -> Data? {
        var d = Data(); var i = s.startIndex
        while i < s.endIndex { guard let j = s.index(i, offsetBy: 2, limitedBy: s.endIndex), let b = UInt8(s[i..<j], radix: 16) else { return nil }; d.append(b); i = j }
        return d
    }
}
