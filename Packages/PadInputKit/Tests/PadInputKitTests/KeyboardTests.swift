import XCTest
@testable import PadInputKit

final class KeyboardLayoutTests: XCTestCase {
    func testGeometryIsSane() {
        for l in PhysicalLayout.allCases {
            let g = KeyboardLayout.make(l)
            XCTAssertEqual(Set(g.keys.map(\.id)).count, g.keys.count)
            for k in g.keys {
                XCTAssertGreaterThanOrEqual(k.x, -1e-9); XCTAssertLessThanOrEqual(k.x + k.w, KeyboardGeometry.width + 1e-9, "\(k)")
                XCTAssertLessThanOrEqual(k.y + k.h, KeyboardGeometry.height + 1e-9, "\(k)")
            }
            // no two keys overlap
            for (i, a) in g.keys.enumerated() { for b in g.keys[(i + 1)...] {
                let ox = min(a.x + a.w, b.x + b.w) - max(a.x, b.x), oy = min(a.y + a.h, b.y + b.h) - max(a.y, b.y)
                XCTAssertFalse(ox > 1e-6 && oy > 1e-6, "overlap \(a.code) \(b.code) in \(l)")
            } }
            // rows fill the width exactly
            for y in [0.72, 2.72, 3.72, 4.72] {
                let row = g.keys.filter { abs($0.y - y) < 1e-6 }
                let covered = row.reduce(0) { $0 + $1.w } + (y == 2.72 && l == .iso ? 1.25 : 0) + (y == 0.72 ? 0 : 0)
                XCTAssertEqual(covered, 15, accuracy: 1e-6, "row \(y) \(l)")
            }
        }
    }

    func testISOvsANSIKeys() {
        let a = KeyboardLayout.make(.ansi), i = KeyboardLayout.make(.iso)
        XCTAssertEqual(i.keys.count, a.keys.count + 1)             // ISO has one extra key (next to left shift)
        XCTAssertEqual(a.keys.first { $0.x == 0 && abs($0.y - 0.72) < 1e-6 }?.code, 50)   // ANSI: ` top-left
        XCTAssertEqual(i.keys.first { $0.x == 0 && abs($0.y - 0.72) < 1e-6 }?.code, 10)   // ISO: section key top-left
        XCTAssertNotNil(i.keys.first { $0.code == 50 && abs($0.y - 3.72) < 1e-6 })         // extra ISO key beside shift
        XCTAssertEqual(i.keys.first { $0.code == 36 }?.h, 2)                                // tall ISO return
        XCTAssertEqual(a.keys.first { $0.code == 36 }?.h, 1)
    }

    func testEveryCharacterKeyHasLegendsInAllSets() {
        for l in PhysicalLayout.allCases { for set in LegendSet.allCases {
            for k in KeyboardLayout.make(l).keys where k.isCharacter && k.code != 49 {
                XCTAssertNotNil(KeyboardLayout.legend(code: k.code, set: set, physical: l), "\(k.code) \(set) \(l)")
            }
        } }
        XCTAssertEqual(KeyboardLayout.legend(code: 0, set: .icelandic, physical: .iso)?.main, "a")
        XCTAssertEqual(KeyboardLayout.legend(code: 27, set: .icelandic, physical: .iso)?.main, "ö")
        XCTAssertEqual(KeyboardLayout.legend(code: 18, set: .us, physical: .ansi)?.shifted, "!")
    }

    func testFunctionRowResolve() {
        let f12 = KeyboardLayout.make(.iso).keys.first { $0.code == 111 }!
        XCTAssertEqual(KeyboardLayout.output(for: f12, fnActive: false), .media(0))
        XCTAssertEqual(KeyboardLayout.output(for: f12, fnActive: true), .key(111))
        let a = KeyboardLayout.make(.iso).keys.first { $0.code == 0 }!
        XCTAssertEqual(KeyboardLayout.output(for: a, fnActive: false), .key(0))
    }

    func testKeyWireRoundTrip() throws {
        let msgs: [Message] = [.key(code: 126, down: true), .key(code: 0x1ff, down: false), .media(key: 22, down: true), .keyboardType(iso: true)]
        var d = FrameDecoder(); var out = [Message]()
        for m in msgs { out += try d.feed(m.encoded()) }
        XCTAssertEqual(out, msgs)
    }
}

final class ModifierMachineTests: XCTestCase {
    let shift: UInt16 = 56, cmd: UInt16 = 55

    func testHoldActsAsNormalModifier() {
        var m = ModifierMachine()
        XCTAssertEqual(m.modDown(shift, now: 0), [.down(shift)])
        m.normalKeyDown(); XCTAssertEqual(m.normalKeyUp(), [])
        XCTAssertEqual(m.modUp(shift, now: 0.1), [.up(shift)])          // used while held -> released even though short
        XCTAssertEqual(m.state(shift), .up)
    }
    func testLongHoldReleases() {
        var m = ModifierMachine(); _ = m.modDown(shift, now: 0)
        XCTAssertEqual(m.modUp(shift, now: 1.0), [.up(shift)])
    }
    func testTapIsOneShotAndReleasesAfterNextKey() {
        var m = ModifierMachine()
        XCTAssertEqual(m.modDown(shift, now: 0), [.down(shift)])
        XCTAssertEqual(m.modUp(shift, now: 0.08), [])
        XCTAssertEqual(m.state(shift), .oneShot)
        m.normalKeyDown()
        XCTAssertEqual(m.state(shift), .oneShot)                         // still applied while the key is down
        XCTAssertEqual(m.normalKeyUp(), [.up(shift)])
        XCTAssertEqual(m.state(shift), .up)
    }
    func testOneShotNotReleasedByKeyThatStartedEarlier() {
        var m = ModifierMachine()
        m.normalKeyDown()                                               // key A down (rollover)
        _ = m.modDown(shift, now: 0); _ = m.modUp(shift, now: 0.05)     // tap shift
        XCTAssertEqual(m.normalKeyUp(), [])                            // A up must not consume it
        m.normalKeyDown(); XCTAssertEqual(m.normalKeyUp(), [.up(shift)])
    }
    func testDoubleTapLocksAndTapUnlocks() {
        var m = ModifierMachine()
        _ = m.modDown(shift, now: 0); _ = m.modUp(shift, now: 0.05)
        XCTAssertEqual(m.modDown(shift, now: 0.2), [])
        XCTAssertEqual(m.modUp(shift, now: 0.25), [])
        XCTAssertEqual(m.state(shift), .locked)
        m.normalKeyDown(); XCTAssertEqual(m.normalKeyUp(), [])          // stays locked
        XCTAssertEqual(m.modDown(shift, now: 5), [.up(shift)])          // tap to unlock
        XCTAssertEqual(m.modUp(shift, now: 5.05), [])
        XCTAssertEqual(m.state(shift), .up)
    }
    func testStaleOneShotIsCancelledByLateTap() {
        var m = ModifierMachine()
        _ = m.modDown(shift, now: 0); _ = m.modUp(shift, now: 0.05)
        XCTAssertEqual(m.modDown(shift, now: 3), [.up(shift)])
        XCTAssertEqual(m.modUp(shift, now: 3.05), [])
        XCTAssertEqual(m.state(shift), .up)
    }
    func testCapsToggles() {
        var m = ModifierMachine()
        XCTAssertEqual(m.modDown(57, now: 0), [.down(57)]); XCTAssertEqual(m.modUp(57, now: 0.05), [])
        XCTAssertEqual(m.state(57), .locked)
        XCTAssertEqual(m.modDown(57, now: 1), [.up(57)]); _ = m.modUp(57, now: 1.05)
        XCTAssertEqual(m.state(57), .up)
    }
    func testIndependentModifiersAndReleaseAll() {
        var m = ModifierMachine()
        _ = m.modDown(shift, now: 0); _ = m.modDown(cmd, now: 0.01)
        XCTAssertEqual(m.releaseAll(), [.up(cmd), .up(shift)].sorted { if case .up(let a) = $0, case .up(let b) = $1 { return a < b }; return false })
        XCTAssertEqual(m.activeCodes, [])
    }
}
