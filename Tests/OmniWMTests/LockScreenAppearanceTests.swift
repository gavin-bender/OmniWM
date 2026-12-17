// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class LockScreenAppearanceTests: XCTestCase {
    func testOnlyTheSelectedUnmirroredScreenMatches() {
        let uuid = UUID().uuidString
        XCTAssertTrue(LockScreenLayout.matches(selected: nil, uuid: uuid, builtIn: true, mirrored: false))
        XCTAssertFalse(LockScreenLayout.matches(selected: nil, uuid: uuid, builtIn: false, mirrored: false))
        XCTAssertFalse(LockScreenLayout.matches(selected: uuid, uuid: nil, builtIn: true, mirrored: false))
        XCTAssertFalse(LockScreenLayout.matches(selected: uuid, uuid: UUID().uuidString, builtIn: true, mirrored: false))
        XCTAssertFalse(LockScreenLayout.matches(selected: uuid, uuid: uuid, builtIn: false, mirrored: true))
        XCTAssertTrue(LockScreenLayout.matches(selected: uuid, uuid: uuid, builtIn: false, mirrored: false))
    }

    func testLayoutCannotCoverCenterOrLowerHalf() throws {
        for (width, height) in [(800, 600), (900, 1440), (1280, 720), (1512, 982), (2560, 1440), (5120, 1440)] {
            let screen = CGRect(x: -width, y: -340, width: width, height: height)
            for expanded in [false, true] {
                let frame = try XCTUnwrap(LockScreenLayout.frame(on: screen, width: 344, expanded: expanded))
                XCTAssertTrue(screen.contains(frame))
                XCTAssertLessThanOrEqual(frame.maxX, screen.midX - 225)
                XCTAssertGreaterThan(frame.minY, screen.midY)
                if !expanded { XCTAssertEqual(frame.height, 104) }
            }
        }
        XCTAssertNil(LockScreenLayout.frame(on: CGRect(x: 0, y: 0, width: 640, height: 480), width: 344))
        XCTAssertNil(LockScreenLayout.frame(on: CGRect(x: 0, y: 0, width: 1680, height: 410), width: 344))
    }

    func testUserSettingsRoundTripAndStyleCannotExposeMetadata() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let style = root.appendingPathComponent("default")
        try FileManager.default.createDirectory(at: style, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "[kaset]\nlockPlayer = \"details\"\nlockBackground = \"lagoon\"".write(
            to: style.appendingPathComponent("shell.toml"), atomically: true, encoding: .utf8
        )
        let file = root.appendingPathComponent("shell.toml")
        try "[profiles.default.kaset]\nlockScreen = true".write(to: file, atomically: true, encoding: .utf8)
        let legacy = ShellConfig.resolve(shellDirectory: root).kaset
        XCTAssertTrue(legacy.lockScreen)
        XCTAssertEqual(legacy.lock, .init())
        var settings = KasetSettings(lockScreen: true)
        settings.lock = .init(player: .details, background: .image, imagePath: "/tmp/family photo.png",
                              music: .gradient, displayUUID: UUID().uuidString)
        XCTAssertTrue(try settings.save(profile: "default", in: root))
        XCTAssertEqual(ShellConfig.resolve(shellDirectory: root).kaset, settings)
        settings.lock = .init()
        XCTAssertTrue(try settings.save(profile: "default", in: root))
        XCTAssertEqual(ShellConfig.resolve(shellDirectory: root).kaset, settings)
        try "[profiles.default.kaset]\nlockScreen = true\nlockDisplay = \"bad\"\nlockPlayer = \"bad\""
            .write(to: file, atomically: true, encoding: .utf8)
        let invalid = ShellConfig.resolve(shellDirectory: root).kaset
        XCTAssertFalse(invalid.lockScreen)
        XCTAssertEqual(invalid.lock.player, .hidden)
    }

    func testStillIsBoundedAndInvalidInputIsIgnored() async throws {
        let url = try XCTUnwrap(ShellDefaults.bundledFile("themes/wallpapers/cozy-dark.jpg"))
        let image = await LockScreenBackdrop.load(.init(background: .image, imagePath: url.path))
        let still = try XCTUnwrap(image)
        XCTAssertLessThanOrEqual(max(still.width, still.height), 1536)
        for path in ["https://invalid.example/test.jpg", "/dev/null", url.deletingLastPathComponent().path] {
            let rejected = await LockScreenBackdrop.load(.init(background: .image, imagePath: path))
            XCTAssertNil(rejected)
        }
    }

    func testCardClearsLabelsAndLayersWhenReused() async throws {
        let image = await LockScreenBackdrop.load(.init(background: .twilight))
        let art = try XCTUnwrap(image)
        let view = LockScreenCardView()
        let item = ShellMedia(title: "Private", artist: "Artist")
        view.update(.init(player: .details, item: item, artwork: art, progress: 0.4, backdrop: art, lyric: "A line"))
        let labels = view.subviews.compactMap { $0 as? NSTextField }
        XCTAssertEqual(labels.map(\.stringValue), ["Private", "Artist", "A line"])
        view.update(.init(player: .cover, item: item, artwork: art, progress: 0.4, backdrop: nil))
        XCTAssertTrue(labels.allSatisfy { $0.isHidden && $0.stringValue.isEmpty })
        view.update(nil)
        XCTAssertNil(view.layer?.contents)
        XCTAssertTrue(view.layer?.sublayers?.allSatisfy { $0.contents == nil } == true)
    }
}
