import Foundation

public struct UsbmuxDevice: Equatable, Sendable {
    public var id: Int
    public var serial: String
    public var connectionType: String
}

public enum UsbmuxError: Error, Equatable {
    case socket(String)
    case protocolError(String)
    /// usbmuxd Result codes: 2 = device not found, 3 = connection refused (nothing listening), 5 = bad version.
    case connectFailed(Int)
}

/// Minimal client for /var/run/usbmuxd (plist protocol, version 1).
/// Packet: 16-byte little-endian header (length, version=1, request=8 plist, tag) + XML plist.
public enum Usbmux {
    public static let socketPath = "/var/run/usbmuxd"

    // MARK: Packets

    public static func packet(_ plist: [String: Any], tag: UInt32) -> [UInt8] {
        let payload = [UInt8](try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
        var out = [UInt8]()
        for v in [UInt32(16 + payload.count), 1, 8, tag] { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        out.append(contentsOf: payload)
        return out
    }

    static let client: [String: Any] = ["ClientVersionString": "PadInput", "ProgName": "PadInput", "kLibUSBMuxVersion": 3]

    public static func listenPacket(tag: UInt32 = 1) -> [UInt8] {
        var m = client; m["MessageType"] = "Listen"
        return packet(m, tag: tag)
    }

    /// `PortNumber` must be in network byte order, hence the swap.
    public static func connectPacket(deviceID: Int, port: UInt16, tag: UInt32 = 1) -> [UInt8] {
        var m = client
        m["MessageType"] = "Connect"; m["DeviceID"] = deviceID; m["PortNumber"] = Int(port.bigEndian)
        return packet(m, tag: tag)
    }

    // MARK: Socket

    static func openSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw UsbmuxError.socket("socket: \(String(cString: strerror(errno)))") }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8CString)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: pathBytes.map { UInt8(bitPattern: $0) }) }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0 else {
            let e = String(cString: strerror(errno)); close(fd)
            throw UsbmuxError.socket("connect \(socketPath): \(e)")
        }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    static func writeAll(_ fd: Int32, _ bytes: [UInt8]) throws {
        var off = 0
        while off < bytes.count {
            let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + off, bytes.count - off) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw UsbmuxError.socket("write failed") }
            off += n
        }
    }

    static func readExactly(_ fd: Int32, _ count: Int) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count)
        var off = 0
        while off < count {
            let n = out.withUnsafeMutableBytes { read(fd, $0.baseAddress! + off, count - off) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw UsbmuxError.socket("connection closed") }
            off += n
        }
        return out
    }

    static func readPacket(_ fd: Int32) throws -> [String: Any] {
        let h = try readExactly(fd, 16)
        let len = Int(h[0]) | Int(h[1]) << 8 | Int(h[2]) << 16 | Int(h[3]) << 24
        guard len >= 16, len < 1 << 20 else { throw UsbmuxError.protocolError("bad length \(len)") }
        let body = try readExactly(fd, len - 16)
        let obj = try PropertyListSerialization.propertyList(from: Data(body), options: [], format: nil)
        guard let d = obj as? [String: Any] else { throw UsbmuxError.protocolError("not a dictionary") }
        return d
    }

    // MARK: Connect

    /// Opens a raw tunnel to `port` on the device. On success the returned fd is a plain byte stream.
    public static func connect(deviceID: Int, port: UInt16) throws -> Int32 {
        let fd = try openSocket()
        do {
            try writeAll(fd, connectPacket(deviceID: deviceID, port: port))
            let r = try readPacket(fd)
            let code = (r["Number"] as? Int) ?? -1
            guard code == 0 else { throw UsbmuxError.connectFailed(code) }
            return fd
        } catch { close(fd); throw error }
    }
}

/// Tracks USB-attached devices via usbmuxd's Listen stream. Only ConnectionType "USB" is kept.
public final class UsbmuxDeviceMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var table: [Int: UsbmuxDevice] = [:]
    private var running = false
    private var currentFD: Int32 = -1
    public var onChange: (() -> Void)?

    public init() {}

    public var devices: [UsbmuxDevice] {
        lock.lock(); defer { lock.unlock() }
        return table.values.sorted { $0.id < $1.id }
    }

    public func start() {
        lock.lock(); if running { lock.unlock(); return }; running = true; lock.unlock()
        let t = Thread { [self] in loop() }
        t.name = "PadInput.usbmux-listen"; t.start()
    }

    public func stop() {
        lock.lock(); running = false; let fd = currentFD; lock.unlock()
        if fd >= 0 { shutdown(fd, SHUT_RDWR) }
    }

    private var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    private func loop() {
        while isRunning {
            do {
                let fd = try Usbmux.openSocket()
                lock.lock(); currentFD = fd; lock.unlock()
                defer { close(fd); lock.lock(); currentFD = -1; table.removeAll(); lock.unlock(); onChange?() }
                try Usbmux.writeAll(fd, Usbmux.listenPacket())
                let r = try Usbmux.readPacket(fd)
                guard (r["Number"] as? Int) == 0 else { throw UsbmuxError.protocolError("Listen rejected") }
                while isRunning {
                    let p = try Usbmux.readPacket(fd)
                    handle(p)
                }
            } catch {
                // usbmuxd unavailable or restarted; retry.
            }
            if isRunning { Thread.sleep(forTimeInterval: 1.0) }
        }
    }

    private func handle(_ p: [String: Any]) {
        switch p["MessageType"] as? String {
        case "Attached":
            guard let props = p["Properties"] as? [String: Any],
                  let id = (p["DeviceID"] as? Int) ?? (props["DeviceID"] as? Int),
                  (props["ConnectionType"] as? String) == "USB" else { return }
            lock.lock(); table[id] = UsbmuxDevice(id: id, serial: (props["SerialNumber"] as? String) ?? "", connectionType: "USB"); lock.unlock()
            onChange?()
        case "Detached":
            guard let id = p["DeviceID"] as? Int else { return }
            lock.lock(); table[id] = nil; lock.unlock()
            onChange?()
        default: break
        }
    }
}
