import Foundation
import PadInputKit

// padprobe --list            list USB devices seen by usbmuxd
// padprobe --bench [N]       measure ping/pong round trip over USB (quit the Mac app first)

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--tcp") {
    // padprobe --tcp [seconds] : act as the Mac on 127.0.0.1:52871 (e.g. the iOS Simulator's listener) and keep the link up,
    // so the iPad app shows "Connected" with a live round-trip time. Handy for screenshots and UI work.
    let secs = args.indices.contains(i + 1) ? (Double(args[i + 1]) ?? 60) : 60
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    var addr = sockaddr_in(); addr.sin_family = sa_family_t(AF_INET); addr.sin_port = WireConstants.defaultPort.bigEndian
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    guard rc == 0 else { print("connect failed (is the app running in the simulator?)"); exit(2) }
    var one: Int32 = 1; setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
    let session = Session(transport: FDTransport(fd: fd), role: .mac, pingInterval: 0.25)
    session.start()
    print("connected; holding for \(Int(secs)) s")
    Thread.sleep(forTimeInterval: secs)
    session.close(); exit(0)
}
if args.contains("--wifi") {
    // padprobe --wifi : list iPads advertising PadInput on Wi-Fi (Bonjour) and whether they are in pairing mode
    let b = WifiBrowser(); b.start()
    Thread.sleep(forTimeInterval: 4)
    let peers = b.peers
    print("Wi-Fi peers: \(peers.map { "\($0.name)\($0.pairingMode ? " [pairing mode]" : "")" })")
    if args.contains("--poke"), let p = peers.first {
        // Unpaired connection attempt: must be refused unless the iPad is in pairing mode (then it only shows a code).
        guard let t = WifiBrowser.connect(to: p) else { print("connect failed"); exit(2) }
        let sec = SecureTransport(inner: t, role: .client(credential: PairingRecord(id: SecureCrypto.random(16), psk: SecureCrypto.random(32), peerName: "probe")), deviceName: "probe")
        let sem = DispatchSemaphore(value: 0)
        sec.onFailure = { print("unknown credential -> \($0)"); sem.signal() }
        sec.onReady = { print("UNEXPECTED: channel became ready"); sem.signal() }
        sec.start()
        if sem.wait(timeout: .now() + 5) == .timedOut { print("no answer within 5 s") }
    }
    exit(peers.isEmpty ? 1 : 0)
}
let monitor = UsbmuxDeviceMonitor()
monitor.start()
Thread.sleep(forTimeInterval: 0.6)
let devices = monitor.devices
if args.contains("--list") || devices.isEmpty {
    print("USB devices: \(devices.map { "\($0.id):\($0.serial)" })")
    exit(devices.isEmpty ? 1 : 0)
}
let count = args.firstIndex(of: "--bench").flatMap { i in args.indices.contains(i + 1) ? Int(args[i + 1]) : nil } ?? 2000

do {
    let fd = try Usbmux.connect(deviceID: devices[0].id, port: WireConstants.defaultPort)
    let transport = FDTransport(fd: fd)
    let sem = DispatchSemaphore(value: 0)
    final class Box: @unchecked Sendable { var sent: UInt64 = 0; var rtt = 0.0 }
    let box = Box()
    transport.onMessage = { m in
        switch m {
        case .pong(_, let t, _): box.rtt = Double(MonotonicClock.nanos() &- t) / 1e6; sem.signal()
        case .ping(let s, let t): transport.send(.pong(seq: s, sentNanos: t, recvNanos: MonotonicClock.nanos()))
        default: break
        }
    }
    transport.start()
    transport.send(.hello(version: WireConstants.version, role: .mac))
    Thread.sleep(forTimeInterval: 0.2)
    var rtts = [Double]()
    var lost = 0
    for i in 0..<count {
        transport.send(.ping(seq: UInt32(i), sentNanos: MonotonicClock.nanos()))
        if sem.wait(timeout: .now() + 1) == .timedOut { lost += 1; continue }
        rtts.append(box.rtt)
        usleep(2000)
    }
    transport.close()
    let s = rtts.sorted()
    func pct(_ p: Double) -> Double { s[min(s.count - 1, Int(Double(s.count) * p))] }
    print(String(format: "RTT over USB, n=%d lost=%d  min %.2f  median %.2f  mean %.2f  p95 %.2f  p99 %.2f  max %.2f ms",
                 s.count, lost, s.first ?? 0, pct(0.5), s.reduce(0, +) / Double(max(s.count, 1)), pct(0.95), pct(0.99), s.last ?? 0))
} catch {
    print("connect failed: \(error)  (is the PadInput iPad app open and in the foreground?)")
    exit(2)
}
