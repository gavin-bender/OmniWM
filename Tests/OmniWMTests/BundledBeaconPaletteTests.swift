// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class BundledBeaconPaletteTests: XCTestCase {
    func testPaletteFrameContainsLightAndDarkRolesWithoutLegacySettingsByte() {
        var theme = ShellTheme.native
        for (role, light, dark) in [
            (ShellRole.surface, "#f0ebe6", "#182028"),
            (.foreground, "#141e28", "#e0eaf4"),
            (.accent, "#334455", "#abcdef"),
            (.border, "#10101080", "#ffffff40")
        ] {
            theme.light[role.rawValue] = NSColor(shellHex: light) ?? .clear
            theme.dark[role.rawValue] = NSColor(shellHex: dark) ?? .clear
        }
        let frame = BundledBeacon.paletteCommand(for: theme)
        XCTAssertEqual(String(decoding: frame, as: UTF8.self),
                       "Pf0ebe6ff 141e28ff 334455ff 10101080 182028ff e0eaf4ff abcdefff ffffff40\n")
        XCTAssertFalse(frame.contains(UInt8(ascii: "S")))
    }

    func testNativePaletteResetsBeaconToItsOwnAppearance() {
        XCTAssertEqual(BundledBeacon.paletteCommand(for: .native), Data("P\n".utf8))
    }
}
