import Foundation

public enum WireConstants {
    /// Bump when the wire format changes incompatibly.
    public static let version: UInt8 = 1
    /// Fixed TCP port the iPad listens on (loopback only, reached via usbmuxd).
    public static let defaultPort: UInt16 = 52871
    public static let maxTouchesPerFrame = 100
}

public enum Role: UInt8, Sendable { case ipad = 1, mac = 2 }

public enum TouchPhase: UInt8, Sendable {
    case began = 0, moved, stationary, ended, cancelled
}

/// One raw touch sample. Positions are in iPad view points (top-left origin).
public struct TouchSample: Equatable, Sendable {
    public var id: UInt8
    public var phase: TouchPhase
    public var x: Float
    public var y: Float
    /// UITouch.timestamp (seconds, system uptime clock of the iPad).
    public var timestamp: Double
    /// Contact radius in points (UITouch.majorRadius); grows when a finger presses harder. 0 = unknown.
    public var radius: Float

    public init(id: UInt8, phase: TouchPhase, x: Float, y: Float, timestamp: Double, radius: Float = 0) {
        self.id = id; self.phase = phase; self.x = x; self.y = y; self.timestamp = timestamp; self.radius = radius
    }
}

public enum Message: Equatable, Sendable {
    case hello(version: UInt8, role: Role)
    case ping(seq: UInt32, sentNanos: UInt64)
    /// `recvNanos` = the replier's own monotonic clock when the ping arrived (for one-way delay analysis).
    case pong(seq: UInt32, sentNanos: UInt64, recvNanos: UInt64 = 0)
    case touches([TouchSample])
    /// iPad touch-surface size in points (sent on connect and on layout change).
    case surface(width: Float, height: Float)
    /// Physical key (macOS virtual keycode) pressed or released. The Mac's input source decides the character.
    case key(code: UInt16, down: Bool)
    /// System/media key (NX_KEYTYPE_*): volume, brightness, play...
    case media(key: UInt8, down: Bool)
    /// Which physical keyboard type the iPad layout mimics (ISO vs ANSI); applied to injected key events.
    case keyboardType(iso: Bool)
    /// Link-security handshake (pairing / authentication). Only valid before the channel is sealed.
    case handshake(kind: UInt8, payload: [UInt8])
    /// AEAD-sealed frame: [u64 counter][ciphertext][tag]. Carries one complete encoded inner frame.
    case sealed([UInt8])
    /// User tuning pushed from the iPad (pointer speed, scroll...).
    case tuning(Tuning)
    /// Mac -> iPad feedback: a drag was grabbed (true) or dropped (false), so the iPad can show/play a cue.
    case grab(on: Bool)
    /// Text to type on the Mac as Unicode (dictation). Never logged.
    case text(String)
}

public struct Tuning: Equatable, Sendable {
    public var pointerSpeed: Float = 1        // multiplier on the accelerated pointer movement
    public var acceleration: Float = 1        // 0 = linear, 1 = default curve, 2 = strong
    public var scrollSpeed: Float = 1
    public var scrollDirection: UInt8 = 0     // 0 follow system, 1 natural, 2 traditional
    public var swipes: Bool = true            // 3-finger Mission Control / Spaces swipes
    public var holdToGrab: Bool = true        // rest a finger to start a drag
    public var holdDelay: Float = 0.45        // seconds
    public var pressToGrab: Bool = false      // experimental: pressing harder (larger contact) grabs
    public init() {}
}

public enum WireError: Error, Equatable {
    case malformed
    case unknownType(UInt8)
    case versionMismatch(UInt8)
}

// MARK: - Encoding
//
// Frame:  [u16 BE body length][body]
// Body:   [u8 type][payload]
//   1 hello   : u8 version, u8 role
//   2 ping    : u32 seq, u64 sentNanos
//   3 pong    : u32 seq, u64 sentNanos, u64 recvNanos
//   4 touches : u8 count, count * (u8 id, u8 phase, f32 x, f32 y, f64 timestamp, f32 radius)
//   5 surface : f32 width, f32 height
//   6 key     : u16 code, u8 down
//   7 media   : u8 key, u8 down
//   8 keyboardType : u8 iso
//   9 handshake : u8 kind, payload...
//  10 sealed  : u64 counter, ciphertext, 16-byte tag
//  11 tuning  : f32 speed, f32 accel, f32 scroll, u8 direction, u8 swipes, u8 hold, f32 holdDelay, u8 press
//  12 grab    : u8 on
//  13 text    : UTF-8 bytes

private enum MsgType: UInt8 { case hello = 1, ping, pong, touches, surface, key, media, keyboardType, handshake, sealed, tuning, grab, text }

extension Message {
    public func encoded() -> [UInt8] {
        var body = [UInt8]()
        body.reserveCapacity(32)
        switch self {
        case .hello(let v, let role):
            body.append(MsgType.hello.rawValue); body.append(v); body.append(role.rawValue)
        case .ping(let seq, let t):
            body.append(MsgType.ping.rawValue); body.putBE(seq); body.putBE(t)
        case .pong(let seq, let t, let r):
            body.append(MsgType.pong.rawValue); body.putBE(seq); body.putBE(t); body.putBE(r)
        case .key(let c, let d):
            body.append(MsgType.key.rawValue); body.append(UInt8(c >> 8)); body.append(UInt8(c & 0xff)); body.append(d ? 1 : 0)
        case .media(let k, let d):
            body.append(MsgType.media.rawValue); body.append(k); body.append(d ? 1 : 0)
        case .handshake(let k, let p):
            precondition(p.count < 60000)
            body.append(MsgType.handshake.rawValue); body.append(k); body.append(contentsOf: p)
        case .sealed(let blob):
            precondition(blob.count < 60000)
            body.append(MsgType.sealed.rawValue); body.append(contentsOf: blob)
        case .tuning(let t):
            body.append(MsgType.tuning.rawValue)
            body.putBE(t.pointerSpeed.bitPattern); body.putBE(t.acceleration.bitPattern); body.putBE(t.scrollSpeed.bitPattern)
            body.append(t.scrollDirection); body.append(t.swipes ? 1 : 0)
            body.append(t.holdToGrab ? 1 : 0); body.putBE(t.holdDelay.bitPattern); body.append(t.pressToGrab ? 1 : 0)
        case .grab(let on):
            body.append(MsgType.grab.rawValue); body.append(on ? 1 : 0)
        case .text(let t):
            let bytes = Array(t.utf8.prefix(8000))
            body.append(MsgType.text.rawValue); body.append(contentsOf: bytes)
        case .keyboardType(let iso):
            body.append(MsgType.keyboardType.rawValue); body.append(iso ? 1 : 0)
        case .surface(let w, let h):
            body.append(MsgType.surface.rawValue); body.putBE(w.bitPattern); body.putBE(h.bitPattern)
        case .touches(let s):
            precondition(s.count <= 255)
            body.reserveCapacity(2 + s.count * 22)
            body.append(MsgType.touches.rawValue); body.append(UInt8(s.count))
            for t in s {
                body.append(t.id); body.append(t.phase.rawValue)
                body.putBE(t.x.bitPattern); body.putBE(t.y.bitPattern); body.putBE(t.timestamp.bitPattern); body.putBE(t.radius.bitPattern)
            }
        }
        var out = [UInt8]()
        out.reserveCapacity(body.count + 2)
        out.append(UInt8(body.count >> 8)); out.append(UInt8(body.count & 0xff))
        out.append(contentsOf: body)
        return out
    }

    static func decode(body: ArraySlice<UInt8>) throws -> Message {
        var r = ByteReader(body)
        let raw = try r.u8()
        guard let type = MsgType(rawValue: raw) else { throw WireError.unknownType(raw) }
        switch type {
        case .hello:
            let v = try r.u8()
            guard let role = Role(rawValue: try r.u8()) else { throw WireError.malformed }
            return .hello(version: v, role: role)
        case .ping: return .ping(seq: try r.u32(), sentNanos: try r.u64())
        case .pong: return .pong(seq: try r.u32(), sentNanos: try r.u64(), recvNanos: try r.u64())
        case .key:
            let hi = UInt16(try r.u8()), lo = UInt16(try r.u8())
            return .key(code: hi << 8 | lo, down: try r.u8() != 0)
        case .media: let k = try r.u8(); return .media(key: k, down: try r.u8() != 0)
        case .keyboardType: return .keyboardType(iso: try r.u8() != 0)
        case .handshake: let k = try r.u8(); return .handshake(kind: k, payload: r.rest())
        case .sealed: return .sealed(r.rest())
        case .tuning:
            var t = Tuning()
            t.pointerSpeed = Float(bitPattern: try r.u32()); t.acceleration = Float(bitPattern: try r.u32()); t.scrollSpeed = Float(bitPattern: try r.u32())
            t.scrollDirection = try r.u8(); t.swipes = try r.u8() != 0
            t.holdToGrab = try r.u8() != 0; t.holdDelay = Float(bitPattern: try r.u32()); t.pressToGrab = try r.u8() != 0
            return .tuning(t)
        case .grab: return .grab(on: try r.u8() != 0)
        case .text: return .text(String(decoding: r.rest(), as: UTF8.self))
        case .surface: return .surface(width: Float(bitPattern: try r.u32()), height: Float(bitPattern: try r.u32()))
        case .touches:
            let n = Int(try r.u8())
            var out = [TouchSample](); out.reserveCapacity(n)
            for _ in 0..<n {
                let id = try r.u8()
                guard let ph = TouchPhase(rawValue: try r.u8()) else { throw WireError.malformed }
                out.append(TouchSample(id: id, phase: ph,
                                       x: Float(bitPattern: try r.u32()),
                                       y: Float(bitPattern: try r.u32()),
                                       timestamp: Double(bitPattern: try r.u64()),
                                       radius: Float(bitPattern: try r.u32())))
            }
            return .touches(out)
        }
    }
}

/// Incremental decoder for a byte stream (handles fragmentation and coalescing).
public struct FrameDecoder {
    private var buffer = [UInt8]()
    private var head = 0
    public init() {}

    public mutating func feed(_ bytes: [UInt8]) throws -> [Message] {
        buffer.append(contentsOf: bytes)
        var out = [Message]()
        while buffer.count - head >= 2 {
            let len = Int(buffer[head]) << 8 | Int(buffer[head + 1])
            guard len > 0 else { throw WireError.malformed }
            guard buffer.count - head - 2 >= len else { break }
            let body = buffer[(head + 2)..<(head + 2 + len)]
            head += 2 + len
            out.append(try Message.decode(body: body))
        }
        if head == buffer.count { buffer.removeAll(keepingCapacity: true); head = 0 }
        else if head > 8192 { buffer.removeFirst(head); head = 0 }
        return out
    }
}

// MARK: - Byte helpers

extension Array where Element == UInt8 {
    mutating func putBE(_ v: UInt32) { for s in stride(from: 24, through: 0, by: -8) { append(UInt8((v >> UInt32(s)) & 0xff)) } }
    mutating func putBE(_ v: UInt64) { for s in stride(from: 56, through: 0, by: -8) { append(UInt8((v >> UInt64(s)) & 0xff)) } }
}

struct ByteReader {
    let bytes: ArraySlice<UInt8>
    var pos: Int
    init(_ b: ArraySlice<UInt8>) { bytes = b; pos = b.startIndex }
    mutating func u8() throws -> UInt8 {
        guard pos < bytes.endIndex else { throw WireError.malformed }
        defer { pos += 1 }
        return bytes[pos]
    }
    mutating func rest() -> [UInt8] { defer { pos = bytes.endIndex }; return Array(bytes[pos...]) }
    mutating func u32() throws -> UInt32 { var v: UInt32 = 0; for _ in 0..<4 { v = v << 8 | UInt32(try u8()) }; return v }
    mutating func u64() throws -> UInt64 { var v: UInt64 = 0; for _ in 0..<8 { v = v << 8 | UInt64(try u8()) }; return v }
}
