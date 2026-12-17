// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class LockScreenMediaTests: XCTestCase {
    private final class Presenter: LockScreenMediaPresenting {
        let (changes, changed) = boundedChanges()
        var accepts = true
        var presented: [LockScreenContent] = []
        var display: String?
        var visible = false

        func show(_ content: LockScreenContent, displayUUID: String?) -> Bool {
            display = displayUUID
            visible = true
            presented.append(content)
            changed.yield()
            return accepts
        }

        func hide() {
            visible = false
            changed.yield()
        }
    }

    private func player() throws -> MediaController {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1600, pixelsHigh: 800, bitsPerSample: 8,
            samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).base64EncodedString()
        let script = #"""
        $| = 1;
        my $item = '"pid":42,"title":"Song","artist":"First","album":"Record","playing":true';
        print qq({$item,"artworkId":"a1","artwork":"\#(png)"}\n);
        while (<STDIN>) {
            if (/pause/) { print qq({"pid":42,"title":"Song","artist":"First","album":"Record","artworkId":"a1"}\n); }
            if (/next/) {
                print qq({"pid":10,"playing":true}\n);
                print qq({"pid":42,"title":"Song","artist":"Second","playing":true}\n);
            }
            if (/previous/) { print qq({"pid":99,"title":"Private","playing":true}\n); }
            if (/play/) { print qq({"pid":0}\n); }
        }
        """#
        return MediaController(adapter: .init(
            executable: URL(fileURLWithPath: "/usr/bin/perl"), arguments: ["-e", script]
        ), resolveOwner: { pid in
            switch pid {
            case 10, 42: MediaProcessOwner(pid: 10, bundle: "com.sertacozercan.Kaset", name: "Kaset")
            case 99: MediaProcessOwner(pid: 99, bundle: "com.apple.WebKit.GPU", name: "Helper")
            default: nil
            }
        })
    }

    func testShellDesktopAndCardShareOneAdapterAndLateArtwork() async throws {
        let media = try player()
        let feed = ShellDataFeed(media: media, deliver: { _ in })
        feed.start()
        defer { feed.stop() }
        feed.setDemand(ShellDataKey.media.bit, cadence: .of([(ShellDataKey.media.bit, nil)]))
        let (events, event) = boundedChanges()
        let desktop = media.subscribe { _ in event.yield() }
        await events.wait { media.media != nil }
        XCTAssertEqual(media.media?.pid, 42)
        XCTAssertEqual(media.media?.ownerPID, 10)
        XCTAssertEqual(media.media?.bundle, "com.sertacozercan.Kaset")
        XCTAssertEqual(media.bitmap("media/a1")?.width, 256)
        media.perform(.pause)
        await events.wait { media.media?.playing == false }

        let presenter = Presenter()
        let card = LockScreenMediaController(
            media: media, appearance: .init(player: .details), presenter: presenter, confirmedLock: { true }
        )
        card.start(locked: true)
        feed.setPaused(true)
        desktop.cancel()
        desktop.cancel()
        XCTAssertNil(feed.current.media)
        XCTAssertTrue(media.listening)
        await presenter.changes.wait { presenter.presented.last?.cover?.width == 1024 }
        XCTAssertEqual(presenter.presented.last?.details?.playing, false)
        media.perform(.next)
        await presenter.changes.wait { presenter.presented.last?.details?.artist == "Second" }
        XCTAssertNil(presenter.presented.last?.cover?.width)
        feed.setPaused(false)
        card.setLocked(false)
        XCTAssertFalse(presenter.visible)
        XCTAssertEqual(feed.current.media?.artist, "Second")
        feed.stop()
        XCTAssertFalse(media.listening)
        XCTAssertNil(media.media)
        XCTAssertNil(media.bitmap("media/a1"))
    }

    func testUnrelatedOwnerAndLossOfSessionClearTheCard() async throws {
        let media = try player()
        let presenter = Presenter()
        let card = LockScreenMediaController(
            media: media, appearance: .init(player: .details), presenter: presenter, confirmedLock: { true }
        )
        card.start(locked: true)
        await presenter.changes.wait { presenter.visible }
        media.perform(.previous)
        await presenter.changes.wait { !presenter.visible }
        XCTAssertTrue(presenter.presented.allSatisfy { $0.details?.title == "Song" })
        card.handle(NSWorkspace.sessionDidResignActiveNotification)
        XCTAssertFalse(media.listening)
        card.handle(NSWorkspace.sessionDidBecomeActiveNotification)
        await presenter.changes.wait { presenter.visible }
        media.perform(.play)
        await presenter.changes.wait { !presenter.visible }
        XCTAssertNil(media.media)
        card.stop()
        XCTAssertFalse(media.listening)
    }

    func testSkipWithMissingWebKitNotificationRecoversFromFreshSnapshot() async {
        let script = #"""
        $| = 1;
        print qq({"pid":42,"title":"First","playing":true}\n);
        my $skipped = 0;
        while (<STDIN>) {
            if (/next/) { $skipped = 1; print qq({"pid":10,"playing":true}\n); }
            if (/snapshot/ && $skipped) { print qq({"pid":42,"title":"Second","playing":true}\n); }
        }
        """#
        let media = MediaController(adapter: .init(
            executable: URL(fileURLWithPath: "/usr/bin/perl"), arguments: ["-e", script]
        ), resolveOwner: { _ in MediaProcessOwner(pid: 10, bundle: "com.sertacozercan.Kaset", name: "Kaset") })
        let presenter = Presenter()
        let card = LockScreenMediaController(
            media: media, appearance: .init(player: .details), presenter: presenter, confirmedLock: { true }
        )
        card.start(locked: true)
        defer { card.stop() }
        await presenter.changes.wait { presenter.presented.last?.details?.title == "First" }
        media.perform(.next)
        await presenter.changes.wait { presenter.presented.last?.details?.title == "Second" }
        XCTAssertTrue(presenter.visible)
    }

    func testSleepReleasesDemandAndWakeResamplesWithoutWidget() async throws {
        let media = try player()
        let presenter = Presenter()
        let card = LockScreenMediaController(
            media: media, appearance: .init(player: .details), presenter: presenter, confirmedLock: { true }
        )
        card.start(locked: false)
        XCTAssertFalse(media.listening)
        card.setLocked(true)
        await presenter.changes.wait { presenter.visible }
        card.handle(NSWorkspace.screensDidSleepNotification)
        XCTAssertFalse(presenter.visible)
        XCTAssertFalse(media.listening)
        card.handle(NSWorkspace.screensDidWakeNotification)
        await presenter.changes.wait { presenter.presented.last?.cover?.width == 1024 && presenter.visible }
        card.setLocked(false)
        XCTAssertFalse(presenter.visible)
        XCTAssertFalse(media.listening)
        card.stop()
    }

    func testControllerShowsFreshCardOnSecondLockWithoutWidget() async throws {
        let controller = WindowAdmissionTestSupport.controller()
        let media = try player()
        let presenter = Presenter()
        let card = LockScreenMediaController(
            media: media, appearance: .init(player: .details), presenter: presenter, confirmedLock: { true }
        )
        controller.lockScreenMedia = card
        controller.lockScreenObserver.screenLockedProvider = { false }
        controller.serviceLifecycleManager.startLockScreenObserver()
        defer {
            controller.lockScreenObserver.stop()
            controller.isLockScreenActive = false
            card.stop()
            controller.layoutRefreshController.resetState()
        }
        for _ in 0 ..< 2 {
            await controller.lockScreenObserver.enqueueLockEventForTests().value
            await presenter.changes.wait { presenter.visible && presenter.presented.last?.cover?.width == 1024 }
            media.perform(.next)
            await presenter.changes.wait { presenter.presented.last?.details?.artist == "Second" }
            controller.lockScreenObserver.handleUnlockEvent()
            XCTAssertFalse(media.listening)
            XCTAssertFalse(presenter.visible)
        }
    }

    func testFailureDisablesPreviewWithoutInterruptingOtherSubscribers() async throws {
        let media = try player()
        let presenter = Presenter()
        presenter.accepts = false
        let other = media.subscribe { _ in }
        let card = LockScreenMediaController(
            media: media, appearance: .init(player: .details), presenter: presenter, confirmedLock: { true }
        )
        card.start(locked: true)
        await presenter.changes.wait { !presenter.presented.isEmpty }
        XCTAssertFalse(presenter.visible)
        XCTAssertTrue(media.listening)
        card.setLocked(false)
        card.setLocked(true)
        XCTAssertEqual(presenter.presented.count, 1)
        other.cancel()
        XCTAssertFalse(media.listening)
    }

    func testUnconfirmedLockNeverPresentsCachedArtwork() async throws {
        let media = try player()
        let (events, event) = boundedChanges()
        let other = media.subscribe { _ in event.yield() }
        await events.wait { media.media != nil }
        let presenter = Presenter()
        let card = LockScreenMediaController(media: media, presenter: presenter, confirmedLock: { false })
        card.start(locked: true)
        XCTAssertTrue(presenter.presented.isEmpty)
        card.stop()
        other.cancel()
    }

    func testCoverOnlyNeverExposesDetailsEvenDuringASkip() async throws {
        let media = try player()
        let presenter = Presenter()
        let card = LockScreenMediaController(media: media, presenter: presenter, confirmedLock: { true })
        card.start(locked: true)
        defer { card.stop() }
        await presenter.changes.wait { presenter.visible }
        XCTAssertTrue(presenter.presented.allSatisfy { $0.details == nil && $0.cover != nil })
        XCTAssertEqual(presenter.presented.last?.compactWidth, 104)
        media.perform(.next)
        await presenter.changes.wait { !presenter.visible }
        XCTAssertTrue(presenter.presented.allSatisfy { $0.details == nil })
    }

    func testBackgroundWithoutPlayerSurvivesWakeAndRequiresNoAdapter() async throws {
        let media = try player()
        let presenter = Presenter()
        let uuid = UUID().uuidString
        let card = LockScreenMediaController(
            media: media, appearance: .init(player: .hidden, background: .lagoon, displayUUID: uuid),
            presenter: presenter, confirmedLock: { true }
        )
        card.start(locked: true)
        defer { card.stop() }
        await presenter.changes.wait { presenter.visible }
        XCTAssertEqual(presenter.display, uuid)
        XCTAssertFalse(media.listening)
        XCTAssertNotNil(presenter.presented.last?.backdrop)
        XCTAssertNil(presenter.presented.last?.details)
        XCTAssertNil(presenter.presented.last?.cover)
        card.handle(NSWorkspace.screensDidSleepNotification)
        XCTAssertFalse(presenter.visible)
        card.handle(NSWorkspace.screensDidWakeNotification)
        XCTAssertTrue(presenter.visible)
        card.handle(NSWorkspace.sessionDidResignActiveNotification)
        XCTAssertFalse(presenter.visible)
        card.handle(NSWorkspace.sessionDidBecomeActiveNotification)
        XCTAssertTrue(presenter.visible)
        card.setLocked(false)
        XCTAssertFalse(presenter.visible)
        card.setLocked(true)
        XCTAssertTrue(presenter.visible)
        XCTAssertFalse(media.listening)
    }

    func testMusicOverrideReturnsToIdleOnPauseAndDropsPrivateContentOnOwnerChange() async throws {
        let media = try player()
        let presenter = Presenter()
        let card = LockScreenMediaController(
            media: media, appearance: .init(player: .details, background: .twilight, music: .blur),
            presenter: presenter, confirmedLock: { true }
        )
        card.start(locked: true)
        defer { card.stop() }
        await presenter.changes.wait { presenter.presented.last?.backdrop?.width == 512 }
        XCTAssertEqual(presenter.presented.last?.details?.title, "Song")
        media.perform(.pause)
        await presenter.changes.wait {
            presenter.presented.last?.details?.playing == false && presenter.presented.last?.backdrop?.width == 768
        }
        let idle = try XCTUnwrap(presenter.presented.last?.backdrop)
        media.perform(.previous)
        await presenter.changes.wait { presenter.presented.last?.details == nil }
        XCTAssertNil(presenter.presented.last?.cover)
        XCTAssertTrue(presenter.presented.last?.backdrop === idle)
        card.configure(.init(player: .hidden))
        XCTAssertFalse(media.listening)
        XCTAssertFalse(presenter.visible)
    }

    func testChangingPrivacyDuringDecodeAndStoppingDoesNotResurrectArtwork() async throws {
        let media = try player()
        let presenter = Presenter()
        let card = LockScreenMediaController(
            media: media, appearance: .init(player: .details, music: .gradient),
            presenter: presenter, confirmedLock: { true }
        )
        card.start(locked: true)
        await presenter.changes.wait { presenter.visible }
        card.configure(.init(player: .hidden, background: .lagoon))
        await presenter.changes.wait { presenter.visible }
        XCTAssertFalse(media.listening)
        XCTAssertNil(presenter.presented.last?.details)
        XCTAssertNil(presenter.presented.last?.cover)
        card.stop()
        XCTAssertFalse(presenter.visible)
    }

    func testTransportOnlyTargetsTheVerifiedOwnerWhileLocked() async throws {
        let media = try player()
        let (events, event) = boundedChanges()
        let subscription = media.subscribe { _ in event.yield() }
        defer { subscription.cancel() }
        await events.wait { media.media?.ownerPID == 10 }
        var commands: [LockScreenTransport.Action] = []
        let transport = LockScreenTransport(media: media, verifiedPID: 10, confirmedLock: { true }) { action, pid in
            XCTAssertEqual(pid, 10)
            commands.append(action)
            return true
        }
        for action in LockScreenTransport.Action.allCases { XCTAssertTrue(transport.dispatch(action)) }
        let unlocked = LockScreenTransport(media: media, verifiedPID: 10, confirmedLock: { false }) { _, _ in
            XCTFail("Dispatched after unlock")
            return true
        }
        XCTAssertFalse(unlocked.dispatch(.toggle))
        media.perform(.previous)
        await events.wait { media.media?.ownerPID == 99 }
        XCTAssertFalse(transport.dispatch(.next))
        XCTAssertEqual(commands, [.previous, .toggle, .next])
    }

    func testTransportFailureDisablesFurtherDispatchWithoutMediaKeyFallback() async throws {
        let media = try player()
        let (events, event) = boundedChanges()
        let subscription = media.subscribe { _ in event.yield() }
        defer { subscription.cancel() }
        await events.wait { media.media?.ownerPID == 10 }
        var sends = 0
        let transport = LockScreenTransport(media: media, verifiedPID: 10, confirmedLock: { true }) { _, _ in
            sends += 1
            return false
        }
        XCTAssertFalse(transport.dispatch(.next))
        XCTAssertFalse(transport.dispatch(.toggle))
        XCTAssertEqual(sends, 1)
        XCTAssertEqual(media.media?.artist, "First")
    }

    func testCardUsesOnlyCachedLyricsAndRevocationClearsTheVisibleLine() async {
        let permissions = ShellNetworkPermissions()
        let lyrics = LyricsController(load: { track in
            XCTAssertEqual(track.title, "Cached")
            return ShellLyrics(lrc: "[00:01]First\n[00:02]Second")
        }, permissions: permissions)
        lyrics.prefetch(.init(title: "Cached", artist: "Example"))
        await lyrics.task?.value
        lyrics.prefetch(nil)
        let script = #"""
        $| = 1;
        print qq({"pid":42,"title":"Cached","artist":"Example","elapsed":2.5,"playing":false}\n);
        while (<STDIN>) {
            if (/next/) { print qq({"pid":42,"title":"No cache","artist":"Example","elapsed":2.5,"playing":false}\n); }
        }
        """#
        let media = MediaController(adapter: .init(
            executable: URL(fileURLWithPath: "/usr/bin/perl"), arguments: ["-e", script]
        ), resolveOwner: { _ in MediaProcessOwner(pid: 10, bundle: "com.sertacozercan.Kaset", name: "Kaset") })
        let presenter = Presenter()
        let card = LockScreenMediaController(
            media: media, appearance: .init(player: .details, lyrics: true), lyrics: lyrics,
            presenter: presenter, confirmedLock: { true }
        )
        card.start(locked: true)
        defer { card.stop() }
        await presenter.changes.wait { presenter.visible }
        XCTAssertEqual(presenter.presented.last?.details?.lyric, "Second")
        var decisions = ShellPermissionDecisions()
        decisions.services.lyrics = false
        _ = permissions.update(decisions: decisions)
        card.lyricsPermissionChanged()
        XCTAssertNil(presenter.presented.last?.details?.lyric)
        XCTAssertEqual(presenter.presented.last?.details?.title, "Cached")
        decisions.services.lyrics = true
        _ = permissions.update(decisions: decisions)
        media.perform(.next)
        await presenter.changes.wait { presenter.presented.last?.details?.title == "No cache" }
        XCTAssertNil(presenter.presented.last?.details?.lyric)
        XCTAssertNil(lyrics.task)
    }

    func testProgressStopsOnPauseAndClamps() {
        var item = ShellMedia()
        item.duration = 100
        item.elapsed = 32
        item.sampledAt = 10
        item.rate = 2
        XCTAssertEqual(LockScreenMediaController.progress(item, now: 14), 0.32)
        item.playing = true
        XCTAssertEqual(LockScreenMediaController.progress(item, now: 14), 0.4)
        XCTAssertEqual(LockScreenMediaController.progress(item, now: 100), 1)
        item.duration = 0
        XCTAssertNil(LockScreenMediaController.progress(item, now: 14))
    }
}
