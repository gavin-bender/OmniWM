// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class MusicWallpaperTests: XCTestCase {
    func testOnlyUserProfileCanEnableEitherSurface() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let style = root.appendingPathComponent("default")
        try FileManager.default.createDirectory(at: style, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "[kaset]\ndesktop = true\nlockScreen = true\nstyle = \"gradient\"\nanimate = true\nreactive = true\nlockLyrics = true".write(
            to: style.appendingPathComponent("shell.toml"), atomically: true, encoding: .utf8
        )
        XCTAssertEqual(ShellConfig.resolve(shellDirectory: root).kaset, KasetSettings())
        var settings = KasetSettings(desktop: true, style: .gradient, displays: [UUID().uuidString, "id-34"])
        settings.animate = true
        settings.reactive = true
        settings.lock.lyrics = true
        XCTAssertTrue(try settings.save(profile: "default", in: root))
        let config = ShellConfig.resolve(shellDirectory: root)
        XCTAssertNil(config.desktopThemeName)
        XCTAssertEqual(config.kaset, settings)
        settings.displays = nil
        settings.desktop = false
        settings.lockScreen = true
        XCTAssertTrue(try settings.save(profile: "default", in: root))
        XCTAssertEqual(ShellConfig.resolve(shellDirectory: root).kaset, settings)
        XCTAssertFalse(try settings.save(profile: "default", in: root))
    }

    func testMotionRequiresPlaybackGradientAndPowerBudget() {
        var settings = KasetSettings(desktop: true, style: .gradient)
        func enabled(_ playing: Bool = true, animations: Bool = true, lowPower: Bool = false) -> Bool {
            MusicGradientMotion.enabled(settings: settings, playing: playing, animations: animations, lowPower: lowPower)
        }
        XCTAssertFalse(enabled())
        settings.animate = true
        XCTAssertTrue(enabled())
        XCTAssertFalse(enabled(false))
        XCTAssertFalse(enabled(animations: false))
        XCTAssertFalse(enabled(lowPower: true))
        settings.style = .blur
        XCTAssertFalse(enabled())
        settings.style = .gradient
        settings.desktop = false
        XCTAssertFalse(enabled())
    }

    func testMotionReusesFieldsAndClearsOnSuspension() async throws {
        let image = await LockScreenBackdrop.load(.init(background: .twilight))
        let still = try XCTUnwrap(image)
        let canvas = CALayer()
        canvas.bounds = CGRect(x: 0, y: 0, width: 1280, height: 720)
        canvas.contents = still
        let motion = MusicGradientMotion()
        motion.update(on: canvas, image: still)
        let fields = try XCTUnwrap(canvas.sublayers)
        XCTAssertEqual(fields.count, 2)
        XCTAssertTrue(fields.allSatisfy { $0.animation(forKey: "drift") != nil })
        motion.update(on: canvas, image: still)
        XCTAssertTrue(canvas.sublayers?.first === fields.first)
        motion.pulse(2)
        XCTAssertEqual(motion.level, 1)
        motion.pulse(.nan)
        XCTAssertEqual(motion.level, 0)
        motion.update(on: canvas, image: nil)
        XCTAssertTrue(canvas.sublayers?.isEmpty ?? true)
        XCTAssertTrue(fields.allSatisfy { $0.animationKeys()?.isEmpty ?? true })
        XCTAssertTrue(canvas.contents as AnyObject === still)
    }

    func testInvalidDisplayListDoesNotEnableAllScreens() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "[profiles.default.kaset]\ndesktop = true\nlockScreen = 1\ndisplays = \"bad\"".write(
            to: root.appendingPathComponent("shell.toml"), atomically: true, encoding: .utf8
        )
        var problems: [String] = []
        let settings = ShellConfig.resolve(shellDirectory: root, problems: &problems).kaset
        XCTAssertFalse(settings.lockScreen)
        XCTAssertEqual(settings.displays, [])
        XCTAssertTrue(problems.contains { $0.contains("kaset.displays") })
        XCTAssertTrue(problems.contains { $0.contains("kaset.lockScreen") })
    }

    func testSelectionFollowsPhysicalDisplayAcrossReconnection() {
        func monitor(_ id: UInt32, _ uuid: String?) -> Monitor {
            Monitor(id: .init(displayId: id), displayId: id, frame: .zero, visibleFrame: .zero,
                    hasNotch: false, name: "Display", displayUUID: uuid, isMain: false)
        }
        let uuid = UUID().uuidString
        let external = monitor(4, uuid)
        let builtIn = monitor(1, nil)
        var settings = KasetSettings(desktop: true)
        XCTAssertTrue(settings.includes(external))
        XCTAssertTrue(settings.includes(builtIn))
        settings.displays = [KasetSettings.key(for: external)]
        XCTAssertFalse(settings.includes(builtIn))
        XCTAssertFalse(settings.includes(monitor(4, UUID().uuidString)))
        XCTAssertTrue(settings.includes(monitor(9, uuid)))
        settings.desktop = false
        XCTAssertFalse(settings.includes(external))
    }

    func testKasetRequiresAnAudioItemAndLiveOwner() throws {
        let media = try player()
        var item = ShellMedia()
        item.bundle = "com.sertacozercan.Kaset"
        item.ownerPID = 10
        item.pid = 42
        XCTAssertEqual(media.kasetOwner(of: item), 10)
        item.isVideo = true
        XCTAssertNil(media.kasetOwner(of: item))
        item.isVideo = false
        item.pid = 8
        XCTAssertNil(media.kasetOwner(of: item))
        item.pid = 42
        item.ownerPID = 99
        XCTAssertNil(media.kasetOwner(of: item))
    }

    func testBarResamplesAfterCoverAndGeometryChanges() async throws {
        let key = ShellBarKey(monitor: .init(displayId: 9))
        let cache = WorkspaceBarWallpaperSamples()
        func sample(_ image: CGImage, width: CGFloat) -> WorkspaceBarWallpaperSamples.Sample {
            let layout = WorkspaceBarWallpaperSamples.Layout(
                screen: CGRect(x: -width, y: 0, width: width, height: 900),
                frame: CGRect(x: -width, y: 870, width: width, height: 30),
                position: .overlappingMenuBar, contrast: .dark, opacity: 0, widgets: [:]
            )
            return cache.sample(layout, image: image, key: key)
        }
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        for gray: CGFloat in [0, 1] {
            context.setFillColor(gray: gray, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
            let cover = try XCTUnwrap(context.makeImage())
            let rendered = await MusicWallpaperRenderer.render(cover, style: .blur)
            let still = try XCTUnwrap(rendered)
            XCTAssertEqual(sample(still, width: 1600).panelDark, gray == 0)
            let rotated = sample(still, width: 600)
            XCTAssertTrue(rotated.image === still)
            XCTAssertEqual(rotated.layout.screen.width, 600)
            XCTAssertEqual(rotated.panelDark, gray == 0)
        }
    }

    private func player() throws -> MediaController {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        func png(_ color: CGColor) throws -> String {
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
            return try XCTUnwrap(rep.representation(using: .png, properties: [:])).base64EncodedString()
        }
        let red = try png(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        let blue = try png(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        let script = #"""
        $| = 1;
        my $one = '"pid":42,"title":"One","artworkId":"a","artwork":"\#(red)"';
        my $two = '"pid":42,"title":"Two","playing":true,"artworkId":"b","artwork":"\#(blue)"';
        print qq({$one,"playing":true}\n);
        my $skipped = 0;
        while (<STDIN>) {
            if (/^pause/) { print qq({$one,"playing":false}\n); }
            if (/^play/) { print qq({$one,"playing":true}\n); }
            if (/^next/) {
                print qq({"pid":42,"title":"Partial","playing":true}\n);
                print qq({$one,"playing":true}\n{$two}\n);
            }
            if (/^previous/) { print qq({"pid":42,"title":"Missing","playing":true}\n); }
            if (/^toggle/) { print qq({"pid":10,"playing":true}\n); $skipped = 1; }
            if (/^snapshot/ && $skipped) { print qq({$two}\n); $skipped = 0; }
            if (/^shuffle/) { print qq({"pid":8,"title":"Other","playing":true,"artworkId":"a"}\n); }
            if (/^repeat/) { print qq({$one,"elapsed":30,"duration":30,"playing":false}\n); }
        }
        """#
        return MediaController(adapter: .init(
            executable: URL(fileURLWithPath: "/usr/bin/perl"), arguments: ["-e", script]
        ), resolveOwner: { pid in
            if pid == 8 { return MediaProcessOwner(pid: 8, bundle: "other", name: "Other") }
            return MediaProcessOwner(pid: 10, bundle: "com.sertacozercan.Kaset", name: "Kaset")
        })
    }

    private func dominantChannel(_ image: CGImage?) throws -> Int {
        let sample = try XCTUnwrap(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        sample.draw(try XCTUnwrap(image), in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try XCTUnwrap(sample.data?.assumingMemoryBound(to: UInt8.self))
        return try XCTUnwrap((0 ..< 3).max { bytes[$0] < bytes[$1] })
    }

    func testBothStylesRapidSkipAndOwnerExitWithoutWidget() async throws {
        let media = try player()
        let (events, event) = boundedChanges()
        let playback = MusicWallpaperPlayback(media: media) { event.yield() }
        XCTAssertFalse(media.listening)
        playback.update(enabled: true, style: .blur)
        defer { playback.update(enabled: false, style: .blur) }
        await events.wait { playback.image != nil }
        XCTAssertEqual(try dominantChannel(playback.image), 0)
        playback.update(enabled: true, style: .gradient)
        await events.wait { playback.image?.width == 768 }
        XCTAssertEqual(try dominantChannel(playback.image), 0)
        let first = playback.image
        media.perform(.next)
        await events.wait { playback.image != nil && playback.image !== first }
        XCTAssertEqual(try dominantChannel(playback.image), 2)
        playback.ownerExited(42)
        XCTAssertNotNil(playback.image)
        playback.ownerExited(10)
        XCTAssertNil(playback.image)
        playback.update(enabled: false, style: .gradient)
        XCTAssertFalse(media.listening)
    }

    func testPauseResumeReusesStillAndLongPauseExpires() async throws {
        let media = try player()
        let (events, event) = boundedChanges()
        let playback = MusicWallpaperPlayback(media: media, pauseGrace: .milliseconds(500)) { event.yield() }
        playback.update(enabled: true, style: .gradient)
        let observer = media.subscribe { _ in event.yield() }
        defer {
            observer.cancel()
            playback.update(enabled: false, style: .gradient)
        }
        await events.wait { playback.image != nil }
        let first = try XCTUnwrap(playback.image)
        media.perform(.pause)
        await events.wait { media.media?.playing == false }
        XCTAssertFalse(playback.playing)
        XCTAssertTrue(playback.image === first)
        media.perform(.play)
        await events.wait { media.media?.playing == true }
        XCTAssertTrue(playback.playing)
        XCTAssertTrue(playback.image === first)
        media.perform(.pause)
        await events.wait { playback.image == nil }
        XCTAssertEqual(media.media?.playing, false)
    }

    func testMissingArtLostNotificationEndedTrackAndOtherPlayer() async throws {
        let media = try player()
        let (events, event) = boundedChanges()
        let playback = MusicWallpaperPlayback(media: media) { event.yield() }
        playback.update(enabled: true, style: .gradient)
        defer { playback.update(enabled: false, style: .gradient) }
        await events.wait { playback.image != nil }
        media.perform(.toggle)
        await events.wait { media.media?.title == "Two" && playback.image != nil }
        XCTAssertEqual(try dominantChannel(playback.image), 2)
        media.perform(.previous)
        await events.wait { playback.image == nil }
        XCTAssertEqual(media.media?.title, "Missing")
        media.perform(.play)
        await events.wait { playback.image != nil }
        media.perform(.repeat)
        await events.wait { playback.image == nil }
        XCTAssertNil(media.media)
        media.perform(.play)
        await events.wait { playback.image != nil }
        media.perform(.shuffle)
        await events.wait { playback.image == nil }
        XCTAssertEqual(media.media?.ownerPID, 8)
        media.perform(.play)
        await events.wait { playback.image != nil }
        media.perform(.stop)
        XCTAssertNil(playback.image)
    }
}
