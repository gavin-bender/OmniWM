// SPDX-License-Identifier: GPL-2.0-only

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class BeaconActivityTests: XCTestCase {
    private let sample = Data((#"B1 {"displays":[42],"kind":"agents","symbol":"terminal","title":"Codex","detail":"Weekly","value":"43% left","selected":"weekly","metrics":[{"id":"weekly","label":"Weekly","value":"43% left","fraction":0.43,"used":0.57}],"choices":[]}"# + "\n").utf8)

    func testFragmentedReply() {
        for split in 0 ..< sample.count {
            var stream = BeaconActivityDecoder()
            XCTAssertNil(stream.receive(sample.prefix(split)))
            let result = stream.receive(sample.dropFirst(split))
            XCTAssertEqual(result?.displays, [42])
            XCTAssertEqual(result?.metric?.used, 0.57)
            XCTAssertEqual(result?.metric?.fraction, 0.43)
            XCTAssertEqual(result?.value, "43% left")
        }
    }

    func testExpandedPageOnlyHoldsItsOwnBarUntilCloseOrDisconnect() {
        let store = BeaconActivityStore()
        var changes = 0
        store.onExpansionChange = { changes += 1 }
        var stream = BeaconActivityDecoder()
        let open = Data(String(decoding: sample, as: UTF8.self)
            .replacingOccurrences(of: "[42]", with: #"[42,43],"expandedDisplay":43"#).utf8)
        store.current = stream.receive(sample)
        XCTAssertEqual(changes, 0)
        store.current = stream.receive(open)
        XCTAssertEqual(store.current?.expandedDisplay, 43)
        store.current = stream.receive(open)
        XCTAssertEqual(changes, 1)
        store.current = stream.receive(sample)
        XCTAssertEqual(changes, 2)
        store.current = stream.receive(open)
        store.current = nil
        XCTAssertEqual(changes, 4)
    }

    func testMalformedAndLargeRepliesCannotPoisonNextFrame() {
        var stream = BeaconActivityDecoder()
        XCTAssertNil(stream.receive(Data("diagnostic\nB1 broken\n".utf8)))
        XCTAssertNil(stream.receive(Data(repeating: 65, count: 65537) + sample))
        let empty = Data((#"B1 {"displays":[],"kind":"","symbol":"","title":"","detail":"","value":"","metrics":[],"choices":[]}"# + "\n").utf8)
        XCTAssertEqual(stream.receive(sample + empty)?.displays, [])
        XCTAssertEqual(stream.receive(sample)?.kind, "agents")
    }

    func testCommandsAreCompatibleWithLegacySettingsAndPaletteFrames() {
        XCTAssertEqual(BundledBeacon.activityCommand(42, "bar 49"), Data("B42 bar 49\n".utf8))
        XCTAssertEqual(BundledBeacon.activityCommand(42, "select timer+music"), Data("B42 select timer+music\n".utf8))
        XCTAssertEqual(BundledBeacon.activityCommand(42, "select keepAwake"), Data("B42 select keepawake\n".utf8))
        XCTAssertNil(BundledBeacon.activityCommand(42, "open\nS"))
        XCTAssertNil(BundledBeacon.activityCommand(42, String(repeating: "a", count: 80)))
    }

    func testActivityFitsFreeCenterAndYieldsBeforeOtherWidgets() {
        func spans(_ width: CGFloat) -> [WorkspaceBarZoneLayout.Span] {
            WorkspaceBarZoneLayout.spans(
                of: [.init(lane: .leading, length: 260, priority: 0),
                     .init(lane: .trailing, length: 200, priority: 1),
                     .init(lane: .center, length: 230)],
                length: width, zones: WorkspaceBarZones(notch: nil, mode: .nativeDynamicIsland),
                spacing: 8, inset: 4
            )
        }
        XCTAssertEqual(spans(1080)[2].start, 425)
        XCTAssertEqual(spans(600).map(\.length), [260, 200, 116])
        XCTAssertEqual(spans(480).map(\.length), [260, 200, 0])
    }
}
