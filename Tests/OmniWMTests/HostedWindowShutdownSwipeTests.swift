// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class HostedWindowShutdownSwipeTests: XCTestCase {
    func testSettingsWindowCanSlideOntoAndOffWorkspaceFour() throws {
        let fixture = try HostedManagementFixture()
        defer { fixture.close() }
        let window = fixture.manager.makeWindow(fixture.definition)
        let monitor = fixture.destinationMonitor
        let layout = CGRect(origin: monitor.frame.origin, size: window.frame.size)
        window.setFrame(layout, display: false)
        let token = try XCTUnwrap(fixture.manager.admitSettingsWindow(window, to: fixture.destinationOther))
        let handle = try XCTUnwrap(fixture.world.handle(for: token))
        let swipe = fixture.controller.layoutRefreshController.workspaceSwipe
        let three = WorkspaceSwipePresentation.Workspace(id: fixture.destination, items: [])
        let four = WorkspaceSwipePresentation.Workspace(id: fixture.destinationOther, items: [.init(handle: handle, frame: layout)])
        for (source, destination) in [(three, four), (four, three)] {
            let incoming = destination.id == four.id
            XCTAssertTrue(fixture.world.setActiveWorkspace(source.id, on: monitor.id))
            fixture.manager.setHidden(incoming, for: token)
            let original = window.frame
            let preparation = WorkspaceSwipePresentation.Preparation(
                monitor: monitor, frame: monitor.visibleFrame, source: source,
                previous: incoming ? nil : destination, next: incoming ? destination : nil
            )
            func makeFlight() -> WorkspaceSwipePresentation.Flight {
                .init(preparation: preparation, destination: destination, axis: .horizontal,
                      cumulative: 0, isNext: incoming, timestamp: 1, recognitionMovement: nil, captureFree: true)
            }
            let flight = makeFlight()
            XCTAssertTrue(swipe.beginLiveSlide(flight))
            let slide = try XCTUnwrap(flight.liveSlide)
            let offset = CGVector(dx: 40, dy: 0)
            XCTAssertTrue(slide.update(source: offset, destination: offset))
            XCTAssertEqual(window.frame.minX, layout.minX + offset.dx)
            XCTAssertTrue(window.isVisible)
            let refresh = fixture.controller.layoutRefreshController
            let entry = try XCTUnwrap(fixture.world.entry(for: token))
            let midSwipeFrame = window.frame
            let conflictingFrame = midSwipeFrame.insetBy(dx: 12, dy: 24)
            _ = LayoutDiffExecutor(refreshController: refresh).prepareFrameOnlyUpdates(
                [.init(token: token, frame: conflictingFrame, forceApply: true)], controller: fixture.controller
            )
            let plan = LayoutRefreshController.WindowPositionPlan(entry: entry, frame: conflictingFrame)
            refresh.applyPositionPlans([plan])
            refresh.applyParkPositionPlans([plan], movablePlans: [plan], animationTick: true)
            refresh.applyHides([.init(entry: entry, monitor: monitor, side: .right)], reason: .workspaceInactive,
                               hiddenPlacementMonitors: [HiddenPlacementMonitorContext(monitor)])
            XCTAssertEqual(window.frame, midSwipeFrame)
            XCTAssertTrue(window.isVisible)
            swipe.cancel(flight, reason: "test")
            XCTAssertFalse(refresh.deferLayoutDuringSwipe(for: token))
            XCTAssertEqual(window.frame, original)
            XCTAssertEqual(window.isVisible, !incoming)
            if !incoming {
                let interrupted = makeFlight()
                XCTAssertTrue(swipe.beginLiveSlide(interrupted))
                XCTAssertTrue(try XCTUnwrap(interrupted.liveSlide).update(source: offset, destination: offset))
                XCTAssertTrue(fixture.controller.parkScratchpadWindow(entry, monitor: monitor))
                XCTAssertFalse(swipe.hasPresentation)
                XCTAssertEqual(window.frame, original)
                XCTAssertFalse(window.isVisible)
                XCTAssertEqual(fixture.world.hiddenState(for: token)?.reason, .scratchpad)
            }
        }
    }

    func testTrackpadReleaseDoesNotProbeFocusForHostedDestinationBeforeLanding() async throws {
        let fixture = try HostedManagementFixture()
        defer { fixture.close() }
        fixture.controller.motionPolicy.animationsEnabled = true
        let settings = fixture.manager.makeWindow(fixture.definition)
        let target = try XCTUnwrap(fixture.manager.admitSettingsWindow(settings, to: fixture.sourceOther))
        let handle = try XCTUnwrap(fixture.world.handle(for: target))
        let monitor = fixture.sourceMonitor
        let source = WorkspaceSwipePresentation.Workspace(id: fixture.source, items: [])
        let destination = WorkspaceSwipePresentation.Workspace(
            id: fixture.sourceOther, items: [.init(handle: handle, frame: settings.frame)]
        )
        let flight = WorkspaceSwipePresentation.Flight(
            preparation: .init(monitor: monitor, frame: monitor.visibleFrame, source: source, previous: nil, next: destination),
            destination: destination, axis: .vertical, cumulative: 210, isNext: true, timestamp: 1,
            recognitionMovement: nil, captureFree: true, focusedWindow: handle
        )
        let display = try XCTUnwrap(NSScreen.main).frame
        let layout = CGRect(x: display.midX - 90, y: display.midY - 60, width: 180, height: 120)
        let panel = NSPanel(contentRect: layout, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(50))
        let member = LiveWorkspaceSlide.Member(
            token: .init(pid: getpid(), windowId: panel.windowNumber),
            window: .init(element: AXUIElementCreateApplication(getpid()), windowId: panel.windowNumber),
            layout: layout, original: layout, parkOrigin: layout.origin, incoming: false
        )
        let slide = LiveWorkspaceSlide(members: [member], viewport: display, dockDisplay: display,
                                       destinationOffset: .init(dx: 0, dy: 1), physicalMoves: .init(available: { true }))
        XCTAssertTrue(slide.followsDisplayLink)
        flight.liveSlide = slide
        let swipe = fixture.controller.layoutRefreshController.workspaceSwipe
        XCTAssertTrue(fixture.world.confirmManagedFocus(fixture.external, in: source.id, activateWorkspaceOnMonitor: false))
        var focusProbes = 0
        fixture.controller.axEventHandler.frontmostApplicationPIDProvider = {
            focusProbes += 1
            return nil
        }
        swipe.install(flight, after: nil)
        defer { swipe.cancel(flight, reason: "test") }

        XCTAssertTrue(swipe.release(timestamp: 1.02, allowFlick: true))
        XCTAssertEqual(flight.motion.target, 1)
        XCTAssertEqual(focusProbes, 0)
        XCTAssertEqual(fixture.world.activeWorkspace(on: monitor.id)?.id, source.id)
    }

    func testShutdownCancelsConcurrentSwipesBeforeRemovalCanSettleFocus() async throws {
        let fixture = try HostedManagementFixture()
        defer { fixture.close() }
        let window = fixture.manager.makeWindow(fixture.definition)
        let token = try XCTUnwrap(fixture.manager.admit(
            window,
            metadata: HostedWindowMetadata(
                appId: fixture.definition.id, title: fixture.definition.title,
                minimumSize: fixture.definition.minimumContentSize
            ), to: fixture.source
        ))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        let wallpaper = OverviewWallpaperCache()
        let frame = fixture.sourceMonitor.frame
        let context = try XCTUnwrap(CGContext(
            data: nil, width: Int(ceil(frame.width)), height: Int(ceil(frame.height)),
            bitsPerComponent: UInt8.bitWidth, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try XCTUnwrap(context.makeImage())
        wallpaper.desktopImageURL = { _ in nil }
        wallpaper.captureWallpaper = { _ in image }
        let backdrop = WorkspaceSwipeBackdrop(wallpaperCache: wallpaper)
        let driver = OverviewPreviewTestDriver()
        defer { driver.finish() }
        let timestamp = fixture.controller.animationClock.now()
        let swipe = WorkspaceSwipePresentation(
            refreshController: fixture.controller.layoutRefreshController,
            previewFactory: { controller in
                WorkspaceSwipePreview(
                    ownedWindowRegistry: controller.ownedWindowRegistry,
                    previewCapture: driver.makeCapture(consumer: .workspaceSwipe),
                    backdrop: backdrop, hasCaptureAccess: { true }, captureDisplay: { _, _ in nil }
                )
            }, mediaTimeProvider: { timestamp }
        )
        fixture.controller.layoutRefreshController.workspaceSwipe = swipe
        fixture.controller.motionPolicy.animationsEnabled = true
        let workspaces = [
            (fixture.destinationMonitor, fixture.destination, fixture.destinationOther),
            (fixture.sourceMonitor, fixture.source, fixture.sourceOther)
        ]
        for (monitor, source, destination) in workspaces {
            let target = WorkspaceSwipePresentation.Workspace(id: destination, items: [])
            swipe.preparation = WorkspaceSwipePresentation.Preparation(
                monitor: monitor, frame: monitor.visibleFrame,
                source: WorkspaceSwipePresentation.Workspace(id: source, items: []), previous: target, next: target
            )
            XCTAssertTrue(swipe.begin(axis: .horizontal, cumulative: -monitor.visibleFrame.width, timestamp: timestamp))
        }
        XCTAssertEqual(Set(swipe.flights.keys), Set(workspaces.map { $0.0.id }))
        let intent = fixture.controller.intentLedger.newestFocusIntentId()
        fixture.clearOperations()

        fixture.manager.shutdown()
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)

        XCTAssertFalse(swipe.hasPresentation)
        XCTAssertEqual(fixture.controller.intentLedger.newestFocusIntentId(), intent)
        XCTAssertEqual(fixture.activationCount, 0)
        XCTAssertNil(fixture.world.entry(for: token))
        XCTAssertNotNil(fixture.world.entry(for: fixture.external))
    }
}
