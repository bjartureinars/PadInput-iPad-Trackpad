import Foundation

/// Byte-stream transport carrying framed `Message`s. USB (usbmuxd) today, Wi-Fi later.
/// Set the callbacks before `start()`. Callbacks may arrive on any thread.
public protocol MessageTransport: AnyObject {
    var onMessage: ((Message) -> Void)? { get set }
    var onClose: (() -> Void)? { get set }
    func start()
    func send(_ message: Message)
    func close()
}

/// Blocking-socket transport over an already-connected file descriptor.
/// A dedicated reader thread keeps receive latency minimal (no run-loop hop).
public final class FDTransport: MessageTransport, @unchecked Sendable {
    public var onMessage: ((Message) -> Void)?
    public var onClose: (() -> Void)?

    private let fd: Int32
    private let writeLock = NSLock()
    private let stateLock = NSLock()
    private var closed = false
    private var decoder = FrameDecoder()

    public init(fd: Int32) {
        self.fd = fd
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    public func start() {
        let t = Thread { [self] in readLoop() }
        t.name = "PadInput.reader"
        t.qualityOfService = .userInteractive
        t.start()
    }

    private func readLoop() {
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            do {
                for m in try decoder.feed(Array(buf[0..<n])) { onMessage?(m) }
            } catch { break }
        }
        finish()
    }

    public func send(_ message: Message) {
        let bytes = message.encoded()
        writeLock.lock(); defer { writeLock.unlock() }
        var off = 0
        while off < bytes.count {
            let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + off, bytes.count - off) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { shutdown(fd, SHUT_RDWR); return }
            off += n
        }
    }

    public func close() { shutdown(fd, SHUT_RDWR) }

    private func finish() {
        stateLock.lock()
        let already = closed; closed = true
        stateLock.unlock()
        if already { return }
        Darwin.close(fd)
        onClose?()
    }
}
