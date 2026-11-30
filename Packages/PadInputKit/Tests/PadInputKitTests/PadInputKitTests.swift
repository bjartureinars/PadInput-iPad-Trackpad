import XCTest
import CoreGraphics
@testable import PadInputKit

final class WireTests: XCTestCase {
    func testRoundTripAll() throws {
        let msgs: [Message] = [
            .hello(version: 1, role: .ipad), .ping(seq: 7, sentNanos: 123456789012), .pong(seq: 9, sentNanos: 5),
            .touches([TouchSample(id: 2, phase: .moved, x: 10.5, y: -3.25, timestamp: 1234.5678),
                      TouchSample(id: 0, phase: .ended, x: 0, y: 1, timestamp: 0.001)]),
            .touches([]),
        ]
        var d = FrameDecoder()
        var out = [Message]()
        for m in msgs { out += try d.feed(m.encoded()) }
        XCTAssertEqual(out, msgs)
    }

    func testFragmentedAndCoalescedStream() throws {
        let msgs: [Message] = (0..<50).map { .ping(seq: UInt32($0), sentNanos: UInt64($0) * 1000) }
        let stream = msgs.flatMap { $0.encoded() }
        var d = FrameDecoder(); var out = [Message]()
        var i = 0
        while i < stream.count { let n = min(3, stream.count - i); out += try d.feed(Array(stream[i..<i + n])); i += n }
        XCTAssertEqual(out, msgs)
        var d2 = FrameDecoder()
        XCTAssertEqual(try d2.feed(stream), msgs)
    }

    func testMalformed() {
        var d = FrameDecoder()
        XCTAssertThrowsError(try d.feed([0, 1, 99]))
        var d2 = FrameDecoder()
        XCTAssertThrowsError(try d2.feed([0, 0]))
    }

    func testSurfaceRoundTrip() throws { var d = FrameDecoder(); XCTAssertEqual(try d.feed(Message.surface(width: 1194, height: 834).encoded()), [.surface(width: 1194, height: 834)]) }
    func testTouchFrameSize() { XCTAssertEqual(Message.touches([TouchSample(id: 0, phase: .moved, x: 0, y: 0, timestamp: 0, radius: 9)]).encoded().count, 2 + 2 + 22) }
}

final class UsbmuxTests: XCTestCase {
    func testHeaderAndPortByteOrder() throws {
        let p = Usbmux.connectPacket(deviceID: 4, port: 52871, tag: 3)
        func le(_ o: Int) -> Int { Int(p[o]) | Int(p[o+1]) << 8 | Int(p[o+2]) << 16 | Int(p[o+3]) << 24 }
        XCTAssertEqual(le(0), p.count); XCTAssertEqual(le(4), 1); XCTAssertEqual(le(8), 8); XCTAssertEqual(le(12), 3)
        let plist = try PropertyListSerialization.propertyList(from: Data(p[16...]), options: [], format: nil) as! [String: Any]
        XCTAssertEqual(plist["MessageType"] as? String, "Connect")
        XCTAssertEqual(plist["DeviceID"] as? Int, 4)
        // 52871 = 0xCE87 -> network order read as host LE value 0x87CE = 34766
        XCTAssertEqual(plist["PortNumber"] as? Int, 0x87CE)
    }
}

final class GestureTests: XCTestCase {
    func testCurveMonotonicAndBounded() {
        let c = PointerCurve.default
        var prev = 0.0
        for v in stride(from: 0.0, through: 5000, by: 25) { let g = c.gain(forSpeed: v); XCTAssertGreaterThanOrEqual(g, prev - 1e-9); prev = g }
        XCTAssertEqual(c.gain(forSpeed: 1e6), 4.0)
    }

    func testClampMultiDisplay() {
        let rects = [CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: 1000, y: 200, width: 500, height: 400)]
        XCTAssertEqual(DisplayGeometry.clamp((1200, 300), to: rects).x, 1200)
        let c = DisplayGeometry.clamp((1200, 50), to: rects)   // above the second display -> snaps to its top edge
        XCTAssertEqual(c.y, 200); XCTAssertEqual(c.x, 1200)
        XCTAssertEqual(DisplayGeometry.clamp((-5, 10), to: rects).x, 0)
    }

    func testLatencyStats() {
        var s = LatencyStats(capacity: 5)
        for v in [5.0, 1, 3, 2, 4, 100] { s.add(v) }
        XCTAssertEqual(s.snapshot?.samples, 5); XCTAssertEqual(s.snapshot?.medianMs, 3)
    }
}
