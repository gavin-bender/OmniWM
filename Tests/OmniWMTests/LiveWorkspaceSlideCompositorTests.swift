// SPDX-License-Identifier: GPL-2.0-only

import AppKit
@testable import OmniWM
import OmniWMSystemGestures
import XCTest

@MainActor
final class LiveWorkspaceSlideCompositorTests: XCTestCase {
    func testVerticalSwipeSkipsOnlyTheParkingStripOnEitherSide() {
        for viewport in [CGRect(x: 0, y: 0, width: 1800, height: 1134), CGRect(x: 1800, y: 1182, width: 3440, height: 1415)] {
            for width: CGFloat in [0, 0.5, 1, 1.5, 2, 348] {
                for x in [viewport.minX - 900 + width, viewport.maxX - width] {
                    let frame = CGRect(x: x, y: viewport.minY, width: 900, height: viewport.height)
                    XCTAssertEqual(LiveWorkspaceSlide.participatesInVerticalSlide(frame, viewport: viewport), width > 1)
                }
            }
        }
    }

    func testCornerDisplaysKeepPhysicalSwipeOnItsOwnScreenThroughReversals() throws {
        let retina = CGRect(x: 0, y: 0, width: 1800, height: 1182)
        let ultrawide = CGRect(x: 1800, y: -1440, width: 3440, height: 1440)
        for (display, other, x, expectedX) in [(retina, ultrawide, 363.5, 363.0), (ultrawide, retina, 1799.5, 1800.0)] {
            let layout = CGRect(x: x, y: display.minY + 48, width: 1437, height: 1134)
            for incoming in [false, true] {
                for direction: CGFloat in [-1, 1] {
                    let stride = display.height * 1.1 * direction
                    let path = try XCTUnwrap(LiveWorkspaceSlide.PhysicalPath(
                        layout: layout, windowSize: layout.size, scale: .init(dx: 1, dy: 1), display: display,
                        otherDisplays: [other], incoming: incoming, destinationOffset: .init(dx: 0, dy: stride),
                        progressBounds: WorkspaceSwipeMotion.progressBounds
                    ))
                    for step in Array(-30...130) + Array((-30...130).reversed()) {
                        let offset = ((incoming ? 1 : 0) - CGFloat(step) / 100) * stride
                        let target = path.target(at: .init(dx: 0, dy: offset))
                        XCTAssertEqual(target.x, expectedX)
                        XCTAssertEqual(target.y, (layout.minY - offset).rounded())
                        XCTAssertTrue(CGRect(origin: target, size: layout.size).intersection(other).isEmpty)
                    }
                }
            }
        }
    }

    func testPhysicalPathRejectsRealCrossingsIncludingOverscrollAndActualWindowWidth() throws {
        let display = CGRect(x: 0, y: 0, width: 1800, height: 1182)
        let other = CGRect(x: 1800, y: -1440, width: 3440, height: 1440)
        func path(x: CGFloat, width: CGFloat, bounds: ClosedRange<Double>) -> LiveWorkspaceSlide.PhysicalPath? {
            .init(layout: CGRect(x: x, y: 48, width: 1437, height: 1134),
                  windowSize: CGSize(width: width, height: 1134), scale: .init(dx: 1, dy: 1),
                  display: display, otherDisplays: [other], incoming: false,
                  destinationOffset: .init(dx: 0, dy: 1200), progressBounds: bounds)
        }
        XCTAssertNil(path(x: 363, width: 1440, bounds: WorkspaceSwipeMotion.progressBounds))
        XCTAssertNil(path(x: 380, width: 1437, bounds: WorkspaceSwipeMotion.progressBounds))
        XCTAssertNotNil(path(x: 380, width: 1437, bounds: 0...1))
        let partial = try XCTUnwrap(path(x: -817, width: 1165, bounds: WorkspaceSwipeMotion.progressBounds))
        XCTAssertEqual(partial.target(at: .zero).x, -817)
    }

    func testMenuBarClampRetriesLatestOriginOnceWithoutResizing() async throws {
        try await verifyClampCorrection(atDisplayEdge: false)
    }

    func testPhysicalTopClampRetriesLatestOriginOnceWithoutResizing() async throws {
        try await verifyClampCorrection(atDisplayEdge: true)
    }

    func testMenuBarClampSixPointsAboveVisibleEdgeStillRetries() async throws {
        try await verifyClampCorrection(atDisplayEdge: false, edgeOffset: 6)
    }

    private func verifyClampCorrection(atDisplayEdge: Bool, edgeOffset: CGFloat = 0) async throws {
        let trace = TrackpadScrollTrace.workspaceReadbacks
        trace.beginCapture()
        defer { trace.endCapture() }
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let frame = CGRect(x: screen.frame.midX, y: screen.visibleFrame.maxY - 160, width: 240, height: 160)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(100))
        let id = panel.windowNumber
        let member = LiveWorkspaceSlide.Member(
            token: .init(pid: getpid(), windowId: id),
            window: .init(element: AXUIElementCreateApplication(getpid()), windowId: id),
            layout: frame, original: frame, parkOrigin: frame.origin, incoming: false
        )
        // Simulate an app pinning the title bar despite accepting the move.
        var submitted: [CGPoint] = []
        let transport = LiveWorkspaceSlide.PhysicalMoves(available: { true }, submit: { moves in
            for index in moves.indices {
                submitted.append(moves[index].target)
                moves[index].accepted = true
            }
        })
        let edge = atDisplayEdge ? screen.frame.maxY : screen.visibleFrame.maxY
        let clamped = ScreenCoordinateSpace.toWindowServer(rect: frame.offsetBy(dx: 0, dy: edge - frame.maxY + edgeOffset))
        @MainActor final class Observation {
            var frame = CGRect.zero
        }
        var readCount = 0
        var holdNextRead = false
        var pendingRead: CheckedContinuation<Void, Never>?
        defer { pendingRead?.resume() }
        let observed = Observation()
        observed.frame = clamped
        let slide = LiveWorkspaceSlide(
            members: [member], viewport: screen.visibleFrame, dockDisplay: screen.frame,
            destinationOffset: .init(dx: 0, dy: 1), physicalMoves: transport,
            readPhysicalWindows: { ids in
                XCTAssertEqual(ids, [UInt32(id)])
                readCount += 1
                let sample = observed.frame
                if holdNextRead {
                    holdNextRead = false
                    await withCheckedContinuation { pendingRead = $0 }
                }
                return [UInt32(id): .init(frame: sample)]
            }
        )
        if edgeOffset != 0 {
            let source = CGVector(dx: 0, dy: 45 + edge - frame.maxY)
            XCTAssertTrue(slide.update(source: source, destination: .zero))
            try await waitForSlideReadback { readCount == 1 }
            XCTAssertEqual(submitted.count, 1, "A lagging near-edge frame is not evidence of a large snap")
        }
        let distances: [CGFloat] = edgeOffset == 0 ? [45, 75, 45] : [120, 150, 120]
        for dy in distances {
            let dy = dy + edge - frame.maxY
            let count = submitted.count
            let source = CGVector(dx: 0, dy: dy)
            let target = ScreenCoordinateSpace.toWindowServer(rect: frame.offsetBy(dx: 0, dy: dy)).origin
            let readsBefore = readCount
            XCTAssertTrue(slide.update(source: source, destination: .zero))
            XCTAssertEqual(readCount, readsBefore, "The display tick must not read WindowServer synchronously")
            XCTAssertEqual(Array(submitted.dropFirst(count)), [target])
            try await waitForSlideReadback { readCount > readsBefore }
            XCTAssertEqual(Array(submitted.dropFirst(count)), [target, target])

            XCTAssertTrue(slide.update(source: source, destination: .zero))
            try await waitForSlideReadback { readCount > readsBefore + 1 }
            XCTAssertEqual(Array(submitted.dropFirst(count)), [target, target])
        }
        let source = CGVector(dx: 0, dy: (edgeOffset == 0 ? 60 : 135) + edge - frame.maxY)
        let latest = ScreenCoordinateSpace.toWindowServer(rect: frame.offsetBy(dx: 0, dy: source.dy)).origin
        let before = submitted.count
        let reads = readCount
        observed.frame.origin = latest
        holdNextRead = true
        XCTAssertTrue(slide.update(source: source, destination: .zero))
        try await waitForSlideReadback { pendingRead != nil }
        // WindowServer can coalesce move notifications and deliver only one,
        // after an app has snapped back but while the earlier read is in flight.
        observed.frame = clamped
        slide.windowFrameChanged(UInt32(id))
        slide.windowFrameChanged(UInt32(id))
        XCTAssertEqual(Array(submitted.dropFirst(before)), [latest], "Do not correct without a confirming sample")
        let staleRead = try XCTUnwrap(pendingRead)
        pendingRead = nil
        staleRead.resume()
        try await waitForSlideReadback { submitted.count == before + 2 }
        XCTAssertEqual(readCount, reads + 2, "Coalesce notifications into one follow-up read")
        XCTAssertEqual(Array(submitted.dropFirst(before)), [latest, latest], "Correct the late snap without waiting for another tick")
        let expectedReadback = "win=\(id) requested=\(latest) latest=\(latest) observed=\(clamped)"
        XCTAssertTrue(trace.dump().contains(expectedReadback), "Trace should distinguish the held target from the actual snap")
        _ = slide.restore(keepingIncomingPlacement: false) { _ in XCTFail("Unexpected restore failure") }
        XCTAssertEqual(panel.frame.size, frame.size)
    }

    func testHeldIncomingWindowDoesNotReplayTheSameMoveEveryTick() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let layout = CGRect(x: screen.frame.midX.rounded(), y: screen.frame.midY.rounded(), width: 240, height: 160)
        let panel = NSPanel(contentRect: layout, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(50))
        let id = UInt32(panel.windowNumber)
        let member = LiveWorkspaceSlide.Member(
            token: .init(pid: getpid(), windowId: Int(id)),
            window: .init(element: AXUIElementCreateApplication(getpid()), windowId: Int(id)),
            layout: layout, original: panel.frame, parkOrigin: layout.origin, incoming: true
        )
        @MainActor final class Observation {
            var frame = CGRect.zero
        }
        let actual = Observation()
        var submitted: [CGPoint] = []
        var reads = 0
        let slide = LiveWorkspaceSlide(
            members: [member], viewport: screen.visibleFrame, dockDisplay: screen.frame,
            destinationOffset: .init(dx: 0, dy: 50),
            physicalMoves: .init(available: { true }, submit: { moves in
                for index in moves.indices {
                    submitted.append(moves[index].target)
                    moves[index].accepted = true
                }
            }), readPhysicalWindows: { _ in
                reads += 1
                return [id: .init(frame: actual.frame)]
            }
        )
        defer { _ = slide.restore(keepingIncomingPlacement: false) { _ in XCTFail("Unexpected restore failure") } }
        XCTAssertFalse(slide.isHoldingOffscreen(member.token))
        let samples: [(CGFloat, CGFloat)] = [(30, 0.5), (40, 24), (50, 24), (40, 24)]
        for (dy, drift) in samples {
            let offset = CGVector(dx: 0, dy: dy)
            let planned = ScreenCoordinateSpace.toWindowServer(rect: layout.offsetBy(dx: 0, dy: dy))
            actual.frame = planned.offsetBy(dx: 0, dy: drift)
            let previous = submitted.count
            XCTAssertTrue(slide.update(source: .zero, destination: offset))
            for _ in 0..<6 {
                let before = reads
                XCTAssertTrue(slide.update(source: .zero, destination: offset))
                try await waitForSlideReadback { reads > before }
            }
            XCTAssertEqual(Array(submitted.dropFirst(previous)),
                           drift > FrameTolerance.frameWrite ? [planned.origin, planned.origin] : [planned.origin])
        }
    }

    private func waitForSlideReadback(_ isFinished: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .milliseconds(250)
        while !isFinished(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertTrue(isFinished(), "Timed out waiting for workspace slide readback")
    }

    func testUnverifiedOrderOwnerNeverBlocksOffscreenTicksOrReversal() async throws {
        _ = NSApplication.shared
        let display = try XCTUnwrap(NSScreen.main).frame
        let layout = CGRect(x: display.midX - 90, y: display.midY - 60, width: 180, height: 120)
        let panel = NSPanel(contentRect: layout, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(50))
        let id = panel.windowNumber
        let member = LiveWorkspaceSlide.Member(
            token: .init(pid: getpid(), windowId: id),
            window: .init(element: AXUIElementCreateApplication(getpid()), windowId: id),
            layout: layout, original: layout, parkOrigin: layout.origin, incoming: false
        )
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let parks = NativeParkedWindows(
            defaults: defaults, owner: { _ in XCTFail("Synchronous owner query"); return nil },
            orderedIn: { _ in XCTFail("Synchronous order query"); return nil },
            enqueueOrder: { _, _ in XCTFail("Unverified order"); return false }, available: { true }
        )
        parks.start()
        defer { parks.stop() }
        var submitted: [CGPoint] = []
        let slide = LiveWorkspaceSlide(
            members: [member], viewport: display, dockDisplay: display,
            destinationOffset: .init(dx: 0, dy: -display.height), nativeParks: parks,
            physicalMoves: .init(available: { true }, submit: { moves in
                for index in moves.indices {
                    submitted.append(moves[index].target)
                    moves[index].accepted = true
                }
            })
        )
        let travel = layout.union(layout.offsetBy(dx: 0, dy: display.height))
        try XCTSkipIf(NSScreen.screens.contains { $0.frame != display && !travel.intersection($0.frame).isEmpty })
        for step in 0..<20 {
            XCTAssertTrue(slide.update(source: .init(dx: 0, dy: display.height - CGFloat(step)), destination: .zero))
        }
        XCTAssertFalse(parks.owns(member.token))
        XCTAssertTrue(slide.update(source: .zero, destination: .zero))
        let original = ScreenCoordinateSpace.toWindowServer(rect: layout).origin
        XCTAssertEqual(submitted.last, CGPoint(x: original.x.rounded(), y: original.y.rounded()))
        _ = slide.restore(keepingIncomingPlacement: false) { _ in XCTFail("Unexpected restore failure") }
    }

    func testDelayedReadbackCannotRevealAWindowAfterItWasReparked() async throws {
        _ = NSApplication.shared
        let display = try XCTUnwrap(NSScreen.main).frame
        let layout = CGRect(x: display.midX - 100, y: display.midY - 100, width: 200, height: 200)
        let away = CGVector(dx: 0, dy: -display.height)
        let travel = layout.union(layout.offsetBy(dx: away.dx, dy: away.dy))
        try XCTSkipIf(NSScreen.screens.contains { $0.frame != display && !travel.intersection($0.frame).isEmpty })
        let panel = NSPanel(contentRect: layout, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(100))
        let id = UInt32(panel.windowNumber)
        let member = LiveWorkspaceSlide.Member(
            token: .init(pid: getpid(), windowId: panel.windowNumber),
            window: .init(element: AXUIElementCreateApplication(getpid()), windowId: panel.windowNumber),
            layout: layout, original: layout, parkOrigin: layout.origin, incoming: false
        )
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let owner = NativeParkedWindows.Owner(pid: getpid(), launchDate: Date())
        var orderedIn = true
        let parks = NativeParkedWindows(
            defaults: defaults, owner: { _ in owner }, orderedIn: { _ in orderedIn },
            order: { _, visible in orderedIn = visible; return true }, available: { true }
        )
        parks.start()
        defer { parks.stop() }
        var pending: CheckedContinuation<[UInt32: LiveWorkspaceSlide.PhysicalSample], Never>?
        var readCount = 0
        let slide = LiveWorkspaceSlide(
            members: [member], viewport: display, dockDisplay: display,
            destinationOffset: .init(dx: 0, dy: -away.dy), nativeParks: parks,
            physicalMoves: .init(available: { true }, submit: { moves in
                for index in moves.indices { moves[index].accepted = true }
            }), readPhysicalWindows: { ids in
                XCTAssertEqual(ids, [id])
                readCount += 1
                return await withCheckedContinuation { pending = $0 }
            }
        )
        defer {
            _ = slide.restore(keepingIncomingPlacement: false) { _ in XCTFail("Unexpected restore failure") }
            pending?.resume(returning: [:])
        }
        XCTAssertTrue(slide.followsDisplayLink)
        let visible = ScreenCoordinateSpace.toWindowServer(rect: layout)
        func finishRead() throws {
            let read = try XCTUnwrap(pending)
            pending = nil
            read.resume(returning: [id: .init(frame: visible)])
        }

        XCTAssertTrue(slide.update(source: away, destination: .zero))
        XCTAssertTrue(slide.update(source: .zero, destination: .zero))
        try await waitForSlideReadback { pending != nil }
        XCTAssertTrue(slide.update(source: away, destination: .zero))
        XCTAssertTrue(slide.update(source: .zero, destination: .zero))
        XCTAssertEqual(readCount, 1)
        try finishRead()
        try await waitForSlideReadback {
            XCTAssertTrue(slide.update(source: .zero, destination: .zero))
            return pending != nil
        }
        XCTAssertFalse(orderedIn, "A read from the previous reveal must not order the window back in")
        try finishRead()
        try await waitForSlideReadback {
            XCTAssertTrue(slide.update(source: .zero, destination: .zero))
            return orderedIn
        }
    }

    func testInteractiveSlideRetriesAbsoluteMovesForUnusualAspectRatios() async throws {
        _ = NSApplication.shared
        let display = try XCTUnwrap(NSScreen.main).frame
        // The scale-toggle protocol truncates this height to 105. WINDOW_MOVE only needs the origin.
        let frame = CGRect(x: display.midX, y: display.midY, width: 160, height: 106)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(100))
        let id = panel.windowNumber
        let member = LiveWorkspaceSlide.Member(
            token: .init(pid: getpid(), windowId: id),
            window: .init(element: AXUIElementCreateApplication(getpid()), windowId: id),
            layout: panel.frame, original: panel.frame, parkOrigin: panel.frame.origin, incoming: false
        )
        var submissions = 0
        let transport = LiveWorkspaceSlide.PhysicalMoves(available: { true }, submit: { moves in
            submissions += 1
            for i in moves.indices {
                let moved = SkyLight.shared.moveWindow(moves[i].window, to: moves[i].target)
                // The first move lands after its acknowledgement deadline.
                moves[i].accepted = moved && submissions != 1
            }
        })
        let slide = LiveWorkspaceSlide(members: [member], viewport: display, dockDisplay: display,
                                       destinationOffset: CGVector(dx: 0, dy: 20), physicalMoves: transport)
        XCTAssertEqual(slide.members.map(\.token), [member.token])
        for dy: CGFloat in [10, -5, 15] {
            XCTAssertTrue(slide.update(source: .init(dx: 0, dy: dy), destination: .zero))
            XCTAssertFalse(slide.ownsTranslation(for: id))
        }
        XCTAssertEqual(submissions, 3)
        _ = slide.restore(keepingIncomingPlacement: false) { _ in XCTFail("Window did not return to its starting position") }
        XCTAssertEqual(submissions, 4)
        let original = ScreenCoordinateSpace.toWindowServer(rect: member.original)
        try await waitForSlideReadback { SkyLight.shared.currentWindowBounds(UInt32(id)) == original }
    }

    func testCoveredWindowWaitsForFrontAndUnexpectedOrderInIsReparkedOnlyWhileHidden() async throws {
        _ = NSApplication.shared
        let display = try XCTUnwrap(NSScreen.main).frame
        let frame = CGRect(x: display.midX - 100, y: display.midY - 60, width: 200, height: 120)
        let panels = (0..<2).map { _ in
            NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        }
        panels.forEach { $0.orderFrontRegardless() }
        defer { panels.forEach { $0.orderOut(nil) } }
        try await Task.sleep(for: .milliseconds(50))
        var members = panels.map { panel in
            LiveWorkspaceSlide.Member(
                token: .init(pid: getpid(), windowId: panel.windowNumber),
                window: .init(element: AXUIElementCreateApplication(getpid()), windowId: panel.windowNumber),
                layout: frame, original: panel.frame, parkOrigin: .init(x: display.maxX - 1, y: frame.minY), incoming: true
            )
        }
        let front = members[1].token
        members[0].coveredBy = front
        let frontID = UInt32(front.windowId)
        let backID = UInt32(members[0].token.windowId)
        let owner = NativeParkedWindows.Owner(pid: getpid(), launchDate: Date())
        let owners = [frontID: owner, backID: owner]
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var hidden: [UInt32] = []
        var revealed: [UInt32] = []
        var orderedIn = Set(owners.keys)
        let parks = NativeParkedWindows(
            defaults: defaults, owner: { owners[$0] }, orderedIn: { orderedIn.contains($0) },
            order: { id, _ in orderedIn.insert(id); return true },
            enqueueOrder: { id, visible in
                if visible { revealed.append(id) } else { hidden.append(id); orderedIn.remove(id) }
                return true
            }, available: { true }
        )
        parks.start()
        defer { parks.stop() }
        let away = CGVector(dx: 0, dy: display.height * 1.1)
        var reads = 0
        var frames: [UInt32: CGRect] = [:]
        let slide = LiveWorkspaceSlide(
            members: members, viewport: display, dockDisplay: display, destinationOffset: away,
            nativeParks: parks, nativeOrderOwners: owners,
            physicalMoves: .init(available: { true }, submit: { moves in
                for i in moves.indices {
                    frames[moves[i].window] = CGRect(origin: moves[i].target, size: frame.size)
                    moves[i].accepted = true
                }
            }), readPhysicalWindows: { ids in
                reads += 1
                return Dictionary(uniqueKeysWithValues: ids.map { id in
                    (id, .init(frame: frames[id] ?? .zero, pid: getpid(), isOrderedIn: orderedIn.contains(id)))
                })
            }
        )
        XCTAssertTrue(slide.update(source: .zero, destination: away))
        try await waitForSlideReadback { reads == 1 }
        orderedIn.insert(frontID)
        slide.windowOrderedIn(front)
        slide.windowOrderedIn(front)
        XCTAssertEqual(hidden.filter { $0 == frontID }.count, 2, "Coalesce duplicate order-in notifications")
        XCTAssertTrue(slide.update(source: .zero, destination: .zero))
        try await waitForSlideReadback { reads == 2 }
        XCTAssertEqual(revealed, [frontID])
        orderedIn.insert(frontID)
        slide.windowOrderedIn(front)
        XCTAssertEqual(hidden.count, 3, "An intentional reveal must not be undone")
        XCTAssertTrue(slide.update(source: .zero, destination: .zero))
        try await waitForSlideReadback { !slide.isHoldingOffscreen(front) }
        XCTAssertEqual(revealed, [frontID])
        XCTAssertTrue(slide.update(source: .zero, destination: .zero))
        try await waitForSlideReadback { revealed.contains(backID) }
        XCTAssertEqual(revealed, [frontID, backID])
        _ = slide.restore(keepingIncomingPlacement: true) { _ in }
    }

    func testDelayedVisibleMovesRevealAndOneFailingWindowDoesNotStopItsNeighbor() async throws {
        _ = NSApplication.shared
        let display = try XCTUnwrap(NSScreen.main).frame
        let frame = CGRect(x: display.midX, y: display.midY, width: 180, height: 107)
        let panels = (0..<2).map { _ in
            NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        }
        panels.forEach { $0.orderFrontRegardless() }
        defer { panels.forEach { $0.orderOut(nil) } }
        try await Task.sleep(for: .milliseconds(50))
        let members = panels.map { panel in
            LiveWorkspaceSlide.Member(
                token: .init(pid: getpid(), windowId: panel.windowNumber),
                window: .init(element: AXUIElementCreateApplication(getpid()), windowId: panel.windowNumber),
                layout: frame, original: panel.frame, parkOrigin: .init(x: display.maxX - 1, y: frame.minY), incoming: true
            )
        }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let owner = NativeParkedWindows.Owner(pid: getpid(), launchDate: Date())
        let owners = Dictionary(uniqueKeysWithValues: members.map { (UInt32($0.window.windowId), owner) })
        var orderedIn = Set(owners.keys)
        var revealRequests: [UInt32] = []
        var synchronousOrderCount = 0
        let parks = NativeParkedWindows(
            defaults: defaults, owner: { owners[$0] }, orderedIn: { orderedIn.contains($0) },
            order: { id, visible in
                synchronousOrderCount += 1
                if visible { orderedIn.insert(id) } else { orderedIn.remove(id) }
                return true
            }, enqueueOrder: { id, visible in
                if visible { revealRequests.append(id) } else { orderedIn.remove(id) }
                return true
            }, available: { true }
        )
        parks.start()
        defer { parks.stop() }
        let healthy = UInt32(panels[0].windowNumber)
        var submitted: [CGPoint] = []
        let transport = LiveWorkspaceSlide.PhysicalMoves(available: { true }, submit: { moves in
            for index in moves.indices where moves[index].window == healthy {
                submitted.append(moves[index].target)
                moves[index].accepted = true
            }
        })
        let away = CGVector(dx: display.width * 1.1, dy: 0)
        var readbacks = 0
        let slide = LiveWorkspaceSlide(
            members: members, viewport: display, dockDisplay: display,
            destinationOffset: away, nativeParks: parks, nativeOrderOwners: owners, physicalMoves: transport,
            readPhysicalWindows: { ids in
                let windows = try? await SkyLight.shared.queryWindowInfoDeferred(windowIds: ids)
                readbacks += 1
                return (windows ?? [:]).mapValues { .init(frame: $0.frame, pid: $0.pid, isOrderedIn: orderedIn.contains($0.id)) }
            }
        )
        XCTAssertTrue(slide.update(source: .zero, destination: away))
        XCTAssertTrue(slide.isHoldingOffscreen(members[0].token))
        // The stale pre-park frame already matches this first reversal target.
        // It must not reveal either window before the new move has been sent.
        XCTAssertTrue(slide.update(source: .zero, destination: .zero))
        XCTAssertTrue(slide.isHoldingOffscreen(members[0].token))
        XCTAssertTrue(slide.isHoldingOffscreen(members[1].token))
        XCTAssertTrue(slide.update(source: .zero, destination: away))
        submitted.removeAll()
        for dx: CGFloat in [60, 50, 40, 30] {
            XCTAssertTrue(slide.update(source: .zero, destination: .init(dx: dx, dy: 0)))
        }
        XCTAssertTrue(slide.isHoldingOffscreen(members[0].token))
        XCTAssertGreaterThanOrEqual(submitted.count, 4)
        let late = try XCTUnwrap(submitted.first)
        XCTAssertTrue(SkyLight.shared.moveWindow(healthy, to: late))
        // Drain the pre-reversal read, then let a single tick request a fresh one.
        try await waitForSlideReadback { readbacks > 0 }
        XCTAssertTrue(revealRequests.isEmpty)
        XCTAssertTrue(slide.update(source: .zero, destination: .init(dx: 20, dy: 0)))
        try await waitForSlideReadback { revealRequests.contains(healthy) }
        XCTAssertEqual(revealRequests, [healthy], "The readback should reveal without a second display tick")
        XCTAssertTrue(slide.isHoldingOffscreen(members[0].token), "Submitting an order is not confirmation")
        XCTAssertTrue(parks.owns(members[0].token))
        orderedIn.insert(healthy)
        try await waitForSlideReadback {
            XCTAssertTrue(slide.update(source: .zero, destination: .init(dx: 20, dy: 0)))
            return !slide.isHoldingOffscreen(members[0].token)
        }
        XCTAssertFalse(parks.owns(members[0].token))
        XCTAssertTrue(slide.isHoldingOffscreen(members[1].token))
        XCTAssertEqual(synchronousOrderCount, 0)
        XCTAssertEqual(SkyLight.shared.currentWindowBounds(healthy)?.size, frame.size)
        XCTAssertTrue(slide.update(source: .zero, destination: .init(dx: 0, dy: 3)))
        await slide.beginLanding()?.value
        XCTAssertEqual(submitted.last, ScreenCoordinateSpace.toWindowServer(rect: frame).origin)
        _ = slide.restore(keepingIncomingPlacement: true) { _ in }
    }

    func testBatchSlideStagesAndRevealsThenHidesSourceBeforeResettingOnCommit() async throws {
        try await exerciseBatchSlide(commit: true)
    }

    func testBatchSlideCancelsToTheOriginalFramesEvenIfResetReplyWasLost() async throws {
        try await exerciseBatchSlide(commit: false)
    }

    func testBatchSlideStagesAndLandsBesideAnotherDisplay() async throws {
        try await exerciseBatchSlide(commit: true, otherDisplay: .beside)
    }

    func testBatchSlideRejectsTravelOntoAnotherDisplay() async throws {
        try await exerciseBatchSlide(commit: false, otherDisplay: .below)
    }

    func testBatchFallbackNamesTheWindowWhoseDrawingIsAlreadyOffset() async throws {
        let trace = TrackpadScrollTrace.shared
        trace.beginCapture()
        defer { trace.endCapture() }
        try await exerciseBatchSlide(commit: false, alreadyTranslatedIndex: 0)
    }

    func testBatchDefersAlreadyTranslatedParkedIncomingWindowWithoutTouchingIt() async throws {
        let trace = TrackpadScrollTrace.shared
        trace.beginCapture()
        defer { trace.endCapture() }
        try await exerciseBatchSlide(commit: true, alreadyTranslatedIndex: 2)
    }

    func testBatchSlideDoesNotPhysicallyCorrectAnIncomingWindowsHeightCap() async throws {
        try await exerciseBatchSlide(commit: false, simulateHeightCap: true)
    }

    func testBatchCancelWaitsForOrderOutAfterQueuedReveal() async throws {
        try await exerciseBatchSlide(commit: false, delayCancelHide: true)
    }

    func testKeyboardBatchParksAnExitedWindowBeforeCommit() async throws {
        try await exerciseBatchSlide(commit: true, parksOutgoingEarly: true)
    }

    func testCancelledKeyboardBatchRestoresAnEarlyParkedWindow() async throws {
        try await exerciseBatchSlide(commit: false, parksOutgoingEarly: true)
    }

    func testLargeBatchKeepsAnimatingWhileGeometryReadbackIsSuspended() async throws {
        try await exerciseBatchSlide(commit: true, windowCount: 10, asyncGeometry: true)
    }

    private enum OtherDisplay: Equatable { case beside, below }

    private func exerciseBatchSlide(commit: Bool, alreadyTranslatedIndex: Int? = nil, simulateHeightCap: Bool = false,
                                    delayCancelHide: Bool = false, otherDisplay: OtherDisplay? = nil,
                                    parksOutgoingEarly: Bool = false, windowCount: Int = 3, asyncGeometry: Bool = false) async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let display = screen.frame
        let displayFrames = switch otherDisplay {
        case .beside: [display, display.offsetBy(dx: -display.width, dy: -display.height)]
        case .below: [display, display.offsetBy(dx: 0, dy: -display.height)]
        case nil: [display]
        }
        let y = simulateHeightCap ? screen.visibleFrame.maxY - 318 : display.midY - 160
        let frame = CGRect(x: display.midX - 90, y: y, width: 180, height: 320)
        let panels = (0..<windowCount).map { index in
            let offset = index == 0 ? 0 : 1 + (index - 1) % 2
            return NSPanel(contentRect: frame.offsetBy(dx: CGFloat(offset) * 70, dy: 0),
                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        }
        panels.forEach { $0.orderFrontRegardless() }
        defer { panels.forEach { $0.orderOut(nil) } }
        let ids = panels.map { UInt32($0.windowNumber) }
        let members = panels.enumerated().map { index, panel in
            LiveWorkspaceSlide.Member(
                token: .init(pid: getpid(), windowId: panel.windowNumber),
                window: .init(element: AXUIElementCreateApplication(getpid()), windowId: panel.windowNumber),
                layout: frame.offsetBy(dx: index == 2 ? 180 : 0, dy: 0),
                original: panel.frame, parkOrigin: panel.frame.origin, incoming: index != 0
            )
        }
        let original = Dictionary(uniqueKeysWithValues: zip(ids, panels.map { ScreenCoordinateSpace.toWindowServer(rect: $0.frame) }))
        var bases = original
        var origins = original.mapValues(\.origin)
        let deferred = alreadyTranslatedIndex.map { ids[$0] }
        if let deferred { origins[deferred]?.x += 40 }
        let originalOrigins = origins
        var stagedMoves: [UInt32] = []
        var heightCap: CGRect?
        var readsAfterHeightCap = 0
        var groups: [Set<UInt32>] = []
        var pending: [OmniWMDockTransform] = []
        var deferBatch = true
        var rejectBatchFrame = false
        var holdGeometry = asyncGeometry
        var pendingGeometryReads = 0
        let geometry: (UInt32) -> LiveWorkspaceSlide.BatchTransforms.Geometry? = { id in
            guard let base = bases[id], let origin = origins[id] else { return nil }
            return (base, CGAffineTransform(translationX: -origin.x, y: -origin.y))
        }
        func readGeometry(_ ids: Set<UInt32>) async -> [UInt32: LiveWorkspaceSlide.BatchTransforms.Geometry] {
            pendingGeometryReads += 1
            defer { pendingGeometryReads -= 1 }
            while holdGeometry && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)) }
            return ids.reduce(into: [:]) { samples, id in samples[id] = geometry(id) }
        }
        func apply(_ transforms: [OmniWMDockTransform]) {
            for transform in transforms {
                XCTAssertEqual(transform.scale, 1)
                origins[transform.window] = CGPoint(x: CGFloat(transform.x), y: CGFloat(transform.y))
            }
        }
        var visible = Set(ids)
        let owner = NativeParkedWindows.Owner(pid: getpid(), launchDate: Date())
        let owners = Dictionary(uniqueKeysWithValues: ids.map { ($0, owner) })
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var queuedReveal = false
        let delayedID = ids[1]
        let order: @MainActor (UInt32, Bool) -> Bool = { id, show in
            if id == delayedID, !show, queuedReveal {
                // Dock processes the earlier reveal first. It acknowledges the hide,
                // but the window is still ordered in until WindowServer publishes it.
                queuedReveal = false
                visible.insert(id)
            } else if show {
                visible.insert(id)
            } else {
                visible.remove(id)
            }
            return true
        }
        let parks = NativeParkedWindows(defaults: defaults, owner: { owners[$0] }, orderedIn: { visible.contains($0) },
                                        order: order, enqueueOrder: { id, show in
            if delayCancelHide, id == delayedID, show {
                queuedReveal = true
                return true
            }
            return order(id, show)
        }, available: { true })
        parks.start()
        defer { parks.stop() }
        for member in members where member.incoming { parks.hide(member.token) }
        let incomingIDs = Set(ids.dropFirst().filter { $0 != deferred })
        let movingIDs = Set(ids.filter { $0 != deferred })
        let inventory = Dictionary(uniqueKeysWithValues: original.map { id, frame in
            (id, WindowServerInfo(id: id, pid: getpid(), level: 0, frame: frame, isOrderedIn: visible.contains(id)))
        })
        let slide = LiveWorkspaceSlide(
            members: members, viewport: display, dockDisplay: display, destinationOffset: .init(dx: 0, dy: -display.height),
            nativeParks: parks, nativeOrderOwners: owners, initialWindows: inventory,
            physicalMoves: .init(available: { true }, submit: { moves in
                for index in moves.indices {
                    let id = moves[index].window
                    XCTAssertFalse(visible.contains(id), "Only hidden windows may be physically staged or restored")
                    stagedMoves.append(id)
                    bases[id]?.origin = moves[index].target
                    origins[id] = moves[index].target
                    moves[index].accepted = true
                }
            }), batchTransforms: .init(available: { true }, enqueue: { transforms in
                if rejectBatchFrame { return false }
                groups.append(Set(transforms.map(\.window)))
                if deferBatch { pending = transforms } else { apply(transforms) }
                return true
            }, submit: { transforms in
                apply(transforms)
                return false // A lost reply must not prevent confirming a successful reset.
            }, geometry: geometry, readGeometry: asyncGeometry ? readGeometry : nil), parksOutgoingDuringBatchSlide: parksOutgoingEarly,
            displayFrames: displayFrames, readPhysicalWindows: { requested in
                if heightCap != nil { readsAfterHeightCap += 1 }
                return Dictionary(uniqueKeysWithValues: requested.compactMap { id in
                    let observed = (id == ids[1] ? heightCap : nil) ?? bases[id]
                    return observed.map { (id, LiveWorkspaceSlide.PhysicalSample(frame: $0, pid: getpid(), isOrderedIn: visible.contains(id))) }
                })
            }
        )
        if otherDisplay == .below {
            XCTAssertFalse(slide.usesBatchTransforms)
            XCTAssertTrue(groups.isEmpty)
            return
        }
        if alreadyTranslatedIndex == 0 {
            XCTAssertFalse(slide.usesBatchTransforms)
            XCTAssertEqual(slide.members.map(\.token), members.dropFirst().map(\.token))
            let fallback = "workspace-batch-fallback reason=drawing-not-at-base win=\(ids[0]) side=outgoing"
            XCTAssertTrue(TrackpadScrollTrace.shared.dump().contains(fallback))
            XCTAssertTrue(groups.isEmpty)
            return
        }
        XCTAssertTrue(slide.usesBatchTransforms)
        if let deferred {
            let entry = "workspace-batch-deferred reason=parked-window-with-existing-transform win=\(deferred) side=incoming"
            XCTAssertTrue(TrackpadScrollTrace.shared.dump().contains(entry))
            XCTAssertNil(slide.membersByWindowId[Int(deferred)])
        }
        let source = CGVector(dx: 0, dy: 20)
        let destination = CGVector(dx: 0, dy: -30)
        XCTAssertTrue(slide.update(source: source, destination: destination))
        if asyncGeometry {
            try await waitForSlideReadback { pendingGeometryReads == 1 }
            rejectBatchFrame = true
            XCTAssertTrue(slide.update(source: .init(dx: 0, dy: 12), destination: destination))
            XCTAssertEqual(groups.count, 1)
            rejectBatchFrame = false
            XCTAssertTrue(slide.update(source: .init(dx: 0, dy: 16), destination: destination))
            XCTAssertEqual(groups, Array(repeating: Set([ids[0]]), count: 2))
            XCTAssertEqual(pendingGeometryReads, 1)
            XCTAssertTrue(visible.isDisjoint(with: incomingIDs))
            holdGeometry = false
            var offset: CGFloat = 20
            try await waitForSlideReadback {
                if groups.last == movingIDs { return true }
                XCTAssertTrue(slide.update(source: .init(dx: 0, dy: offset), destination: destination))
                offset = offset == 20 ? 21 : 20
                return false
            }
        } else {
            XCTAssertEqual(groups, [movingIDs])
        }
        XCTAssertEqual(Set(stagedMoves), incomingIDs)
        XCTAssertTrue(visible.isDisjoint(with: incomingIDs), "Do not reveal until WindowServer reports the translation")
        if incomingIDs.count == 2 {
            apply(pending.filter { $0.window != ids[2] })
            XCTAssertTrue(slide.update(source: source, destination: destination))
            XCTAssertTrue(visible.isDisjoint(with: incomingIDs), "Don't reveal a ready window alone while its neighbor is still publishing")
        }
        apply(pending)
        deferBatch = false
        XCTAssertTrue(slide.update(source: source, destination: destination))
        if asyncGeometry {
            try await waitForSlideReadback {
                if incomingIDs.isSubset(of: visible) { return true }
                XCTAssertTrue(slide.update(source: source, destination: destination))
                return false
            }
        }
        if delayCancelHide {
            XCTAssertTrue(queuedReveal)
            XCTAssertFalse(visible.contains(delayedID))
            let drawing = origins[delayedID]
            let stagedBase = bases[delayedID]
            let moveCount = stagedMoves.filter { $0 == delayedID }.count
            let delayed = members[1].token
            let unresolved = slide.restore(keepingIncomingPlacement: false) { _ in XCTFail("Unexpected restore") }
            XCTAssertEqual(unresolved.map(\.token), [delayed])
            XCTAssertEqual(slide.pendingBatchCancelHides, [delayed])
            XCTAssertTrue(visible.contains(delayedID), "The queued reveal published before order-out")
            XCTAssertEqual(origins[delayedID], drawing, "Don't clear the translation until order-out is confirmed")
            XCTAssertEqual(bases[delayedID], stagedBase)
            XCTAssertEqual(stagedMoves.filter { $0 == delayedID }.count, moveCount, "Don't physically park a visible window")
            XCTAssertEqual(origins[ids[0]], original[ids[0]]?.origin, "The source can already be restored")
            XCTAssertEqual(bases[ids[2]], original[ids[2]], "A confirmed hidden neighbor can already be restored")
            visible.remove(delayedID)
            XCTAssertTrue(parks.confirmSlideHide(delayed), "Later readback can now admit cleanup")
            return
        }
        XCTAssertTrue(incomingIDs.isSubset(of: visible))
        try await waitForSlideReadback { members.dropFirst().allSatisfy { !slide.isHoldingOffscreen($0.token) } }
        if parksOutgoingEarly {
            let exit = CGVector(dx: 0, dy: display.height)
            deferBatch = true
            XCTAssertTrue(slide.update(source: exit, destination: .zero))
            XCTAssertTrue(slide.update(source: exit, destination: .zero))
            XCTAssertTrue(visible.contains(ids[0]), "Keep the source visible while its exit transform is pending")
            apply(pending)
            deferBatch = false
            XCTAssertTrue(slide.update(source: exit, destination: .zero))
            XCTAssertFalse(visible.contains(ids[0]))
            XCTAssertTrue(slide.isHoldingOffscreen(members[0].token))
        }
        if simulateHeightCap {
            let id = ids[1]
            let base = try XCTUnwrap(bases[id])
            let titleBarEdge = ScreenCoordinateSpace.toWindowServer(rect: screen.visibleFrame).minY
            XCTAssertEqual(titleBarEdge - base.minY, 2, accuracy: 0.01)
            heightCap = CGRect(x: base.minX, y: base.minY + 2, width: base.width, height: base.height - 2)
            slide.windowFrameChanged(id)
            // Let any notification-driven task finish while the fake slide is still live.
            try await Task.sleep(for: .milliseconds(15))
            XCTAssertEqual(readsAfterHeightCap, 0, "Do not read batch-owned windows for physical clamp recovery")
            XCTAssertEqual(stagedMoves, Array(ids.dropFirst()), "Only staging may physically move the incoming windows")
        }
        if commit {
            deferBatch = true
            XCTAssertEqual(slide.prepareBatchCommit(), LiveWorkspaceSlide.BatchCommitStatus.waiting)
            XCTAssertFalse(visible.contains(ids[0]))
            let motionGroupCount = groups.count
            try await waitForSlideReadback {
                if groups.count > motionGroupCount { return true }
                XCTAssertEqual(slide.prepareBatchCommit(), .waiting)
                return false
            }
            XCTAssertEqual(groups.last, movingIDs)
            apply(pending)
            var status = LiveWorkspaceSlide.BatchCommitStatus.waiting
            try await waitForSlideReadback {
                if status == .waiting { status = slide.prepareBatchCommit() }
                return status != .waiting
            }
            XCTAssertEqual(status, .ready)
            XCTAssertTrue(slide.restore(keepingIncomingPlacement: true) { _ in XCTFail("Unexpected restore") }.isEmpty)
            XCTAssertEqual(Set(stagedMoves), incomingIDs)
            XCTAssertEqual(stagedMoves.count, incomingIDs.count)
        } else {
            XCTAssertTrue(slide.restore(keepingIncomingPlacement: false) { _ in XCTFail("Unexpected restore") }.isEmpty)
            XCTAssertEqual(visible, [ids[0]])
            XCTAssertEqual(bases, original)
        }
        for id in movingIDs { XCTAssertEqual(origins[id], bases[id]?.origin) }
        if let deferred {
            XCTAssertEqual(origins[deferred], originalOrigins[deferred])
            XCTAssertEqual(bases[deferred], original[deferred])
            XCTAssertFalse(visible.contains(deferred), "Normal workspace placement owns the deferred reveal")
            XCTAssertTrue(groups.allSatisfy { !$0.contains(deferred) })
        }
    }

    func testPartialGestureWithUnavailableCompositorKeepsWindowAndCreatesNoOverlay() throws {
        _ = NSApplication.shared
        let display = try XCTUnwrap(NSScreen.main).frame
        let frame = CGRect(x: display.midX, y: display.maxY - 180, width: 240, height: 160)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        let id = panel.windowNumber
        let member = LiveWorkspaceSlide.Member(
            token: .init(pid: getpid(), windowId: id),
            window: .init(element: AXUIElementCreateApplication(getpid()), windowId: id),
            layout: panel.frame, original: panel.frame, parkOrigin: frame.origin, incoming: false
        )
        let visible = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
        let slide = LiveWorkspaceSlide(members: [member], viewport: display, dockDisplay: display,
                                       physicalMoves: .init(available: { false }))
        XCTAssertFalse(slide.followsDisplayLink)
        XCTAssertTrue(slide.members.isEmpty)
        XCTAssertNil(slide.membersByWindowId[id])
        for dy: CGFloat in [0, 10, 45, 90, 40, 0] {
            XCTAssertTrue(slide.update(source: .init(dx: 0, dy: dy), destination: .zero))
            XCTAssertEqual(panel.frame, member.original)
            XCTAssertEqual(Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber)), visible)
        }
        _ = slide.restore(keepingIncomingPlacement: false) { _ in XCTFail("Unclaimed window was moved") }
    }

    func testPhysicalMovesAcrossManyWindowsShareEachFrame() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OMNIWM_LIVE_CHECKS"] == "1")
        try XCTSkipUnless(omniwm_dock_slide_available())
        _ = NSApplication.shared
        let display = try XCTUnwrap(NSScreen.main).frame
        let panels = (0..<8).map { index in
            let frame = CGRect(x: display.midX + CGFloat(index * 4), y: display.midY, width: 64, height: 64)
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.orderFrontRegardless()
            return panel
        }
        defer { panels.forEach { $0.orderOut(nil) } }
        try await Task.sleep(for: .milliseconds(100))
        let starts = panels.map { ScreenCoordinateSpace.toWindowServer(rect: $0.frame).origin }
        var serial: [Double] = []
        var batched: [Double] = []
        var enqueued: [Double] = []
        enum Path: Int, CaseIterable { case serial, batch, enqueue }
        for step in 0..<16 {
            for path in Path.allCases {
                var moves = zip(panels, starts).map { panel, start in
                    OmniWMPhysicalSlideMove(window: UInt32(panel.windowNumber),
                        target: CGPoint(x: start.x, y: start.y + CGFloat(step + path.rawValue * 24)), accepted: false)
                }
                let count = moves.count
                let start = ProcessInfo.processInfo.systemUptime
                switch path {
                case .enqueue:
                    omniwm_dock_slide_enqueue_windows(&moves, count)
                    enqueued.append(ProcessInfo.processInfo.systemUptime - start)
                    XCTAssertTrue(moves.allSatisfy(\.accepted))
                case .batch:
                    omniwm_dock_slide_move_windows(&moves, count)
                    batched.append(ProcessInfo.processInfo.systemUptime - start)
                    XCTAssertTrue(moves.allSatisfy(\.accepted))
                case .serial:
                    for move in moves { XCTAssertTrue(omniwm_dock_slide_move_window(move.window, move.target)) }
                    serial.append(ProcessInfo.processInfo.systemUptime - start)
                }
                // Dock acknowledgement precedes WindowServer publication.
                let deadline = ContinuousClock.now + .milliseconds(150)
                while ContinuousClock.now < deadline, moves.contains(where: {
                    SkyLight.shared.currentWindowBounds($0.window)?.origin != $0.target
                }) {
                    try await Task.sleep(for: .milliseconds(2))
                }
                for move in moves {
                    XCTAssertEqual(SkyLight.shared.currentWindowBounds(move.window),
                                   CGRect(origin: move.target, size: CGSize(width: 64, height: 64)))
                }
            }
        }
        print("Eight-window median submission time (ms): serial \(serial.sorted()[8] * 1000), batch \(batched.sorted()[8] * 1000), enqueue \(enqueued.sorted()[8] * 1000)")
    }

    func testHorizontalDockMovesPreserveWindowSizeAndRejectOtherAxes() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OMNIWM_LIVE_CHECKS"] == "1")
        try XCTSkipUnless(omniwm_dock_slide_available())
        _ = NSApplication.shared
        let display = try XCTUnwrap(NSScreen.main).frame
        let initial = CGRect(x: display.minX + 32, y: display.minY + 80, width: 320, height: 256)
        let panel = NSPanel(contentRect: initial, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(100))
        let id = UInt32(panel.windowNumber)
        let original = ScreenCoordinateSpace.toWindowServer(rect: panel.frame)
        XCTAssertFalse(omniwm_dock_scroll_window(id, original.offsetBy(dx: 12, dy: 50)))
        XCTAssertFalse(omniwm_dock_scroll_window(id, original.insetBy(dx: 10, dy: 0)))
        var confirmed = 0
        for delta: CGFloat in [12, 24, 36, 48, 36, 24, 12, 0] {
            let target = original.offsetBy(dx: delta, dy: 0)
            if omniwm_dock_scroll_window(id, target) {
                var base = CGRect.zero
                var matrix = CGAffineTransform.identity
                XCTAssertTrue(omniwm_dock_slide_geometry(id, &base, &matrix))
                XCTAssertTrue(omniwm_dock_slide_at_position(matrix, target.origin))
                XCTAssertEqual(base.size, original.size)
                if delta != 0 { confirmed += 1 }
            } else {
                panel.setFrameOrigin(ScreenCoordinateSpace.toAppKit(rect: target).origin)
            }
            try await Task.sleep(for: .milliseconds(12))
        }
        XCTAssertGreaterThan(confirmed, 0)
    }

    func testPhysicalSlideReversesAfterParkingAndRestoresOnCancellation() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OMNIWM_LIVE_CHECKS"] == "1")
        try XCTSkipUnless(omniwm_dock_slide_available())
        _ = NSApplication.shared
        let display = try XCTUnwrap(NSScreen.main).frame
        let frame = CGRect(x: display.midX - 128, y: display.midY, width: 256, height: 256)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(100))
        let id = panel.windowNumber
        let member = LiveWorkspaceSlide.Member(
            token: .init(pid: getpid(), windowId: id),
            window: .init(element: AXUIElementCreateApplication(getpid()), windowId: id),
            layout: frame, original: frame, parkOrigin: frame.origin, incoming: false
        )
        let distance = display.height * 1.1
        let bounds = WorkspaceSwipeMotion.progressBounds
        let travel = frame.offsetBy(dx: 0, dy: -distance * bounds.lowerBound)
            .union(frame.offsetBy(dx: 0, dy: -distance * bounds.upperBound))
        try XCTSkipIf(NSScreen.screens.contains { $0.frame != display && !travel.intersection($0.frame).isEmpty })
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let owner = NativeParkedWindows.Owner(pid: getpid(), launchDate: Date())
        let parks = NativeParkedWindows(defaults: defaults, owner: { $0 == UInt32(id) ? owner : nil })
        parks.start()
        defer { parks.stop() }
        let slide = LiveWorkspaceSlide(members: [member], viewport: display, dockDisplay: display,
                                       destinationOffset: CGVector(dx: 0, dy: distance),
                                       progressBounds: WorkspaceSwipeMotion.progressBounds, nativeParks: parks) { _, target, _ in
            panel.setFrameOrigin(target.origin)
            return true
        }
        for dy: CGFloat in [-24, -48, -72] {
            XCTAssertTrue(slide.update(source: .init(dx: 0, dy: dy), destination: .zero))
            try await Task.sleep(for: .milliseconds(12))
            var base = CGRect.zero
            var drawing = CGAffineTransform.identity
            XCTAssertTrue(omniwm_dock_slide_geometry(UInt32(id), &base, &drawing))
            XCTAssertEqual(base, ScreenCoordinateSpace.toWindowServer(rect: frame.offsetBy(dx: 0, dy: dy)))
            XCTAssertTrue(omniwm_dock_slide_at_position(drawing, base.origin))
        }
        XCTAssertTrue(slide.update(source: .init(dx: 0, dy: -distance), destination: .zero))
        XCTAssertTrue(parks.owns(member.token))
        XCTAssertEqual(SkyLight.shared.isWindowOrderedIn(UInt32(id)), false)
        // Reverse direction without lifting, then leave the display again.
        let returning = frame.offsetBy(dx: 0, dy: -24)
        XCTAssertTrue(slide.update(source: .init(dx: 0, dy: -24), destination: .zero))
        XCTAssertTrue(parks.owns(member.token))
        try await waitForSlideReadback {
            XCTAssertTrue(slide.update(source: .init(dx: 0, dy: -24), destination: .zero))
            return !parks.owns(member.token)
        }
        XCTAssertFalse(parks.owns(member.token))
        XCTAssertEqual(SkyLight.shared.isWindowOrderedIn(UInt32(id)), true)
        XCTAssertEqual(SkyLight.shared.currentWindowBounds(UInt32(id)), ScreenCoordinateSpace.toWindowServer(rect: returning))
        XCTAssertTrue(slide.update(source: .init(dx: 0, dy: -distance), destination: .zero))
        XCTAssertTrue(parks.owns(member.token))
        XCTAssertTrue(slide.restore(keepingIncomingPlacement: false) { _ in XCTFail("restore failed") }.isEmpty)
        try await Task.sleep(for: .milliseconds(12))
        XCTAssertEqual(SkyLight.shared.isWindowOrderedIn(UInt32(id)), true)
        XCTAssertEqual(SkyLight.shared.currentWindowBounds(UInt32(id)), ScreenCoordinateSpace.toWindowServer(rect: frame))
    }

    func testPartialDragKeepsParkedIncomingWindowHiddenUntilItEntersAndHidesItOnReturn() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OMNIWM_LIVE_CHECKS"] == "1")
        try XCTSkipUnless(omniwm_dock_slide_available())
        _ = NSApplication.shared
        let display = try XCTUnwrap(NSScreen.main).frame
        let layout = CGRect(x: display.midX - 80, y: display.midY, width: 160, height: 160)
        let park = CGRect(origin: CGPoint(x: display.maxX - 1, y: layout.minY), size: layout.size)
        let panel = NSPanel(contentRect: layout, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        let id = panel.windowNumber
        let member = LiveWorkspaceSlide.Member(
            token: .init(pid: getpid(), windowId: id),
            window: .init(element: AXUIElementCreateApplication(getpid()), windowId: id),
            layout: layout, original: park, parkOrigin: park.origin, incoming: true
        )
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let identity = NativeParkedWindows.Owner(pid: getpid(), launchDate: Date())
        let parks = NativeParkedWindows(defaults: defaults, owner: { _ in identity })
        parks.start()
        defer { parks.stop() }
        parks.hide(member.token)
        panel.setFrameOrigin(park.origin)
        try await Task.sleep(for: .milliseconds(40))
        let away = CGVector(dx: 0, dy: -display.height)
        try XCTSkipIf(NSScreen.screens.contains {
            $0.frame != display && !layout.union(layout.offsetBy(dx: 0, dy: away.dy)).intersection($0.frame).isEmpty
        })
        let slide = LiveWorkspaceSlide(members: [member], viewport: display, dockDisplay: display,
                                       destinationOffset: away, nativeParks: parks) { _, frame, _ in
            panel.setFrameOrigin(frame.origin)
            return true
        }
        defer { _ = slide.restore(keepingIncomingPlacement: false) { _ in XCTFail("Failed to restore parked window") } }
        XCTAssertTrue(slide.update(source: .zero, destination: away))
        XCTAssertTrue(slide.isHoldingOffscreen(member.token))
        XCTAssertEqual(SkyLight.shared.isWindowOrderedIn(UInt32(id)), false)
        let partial = CGVector(dx: 0, dy: -display.height * 0.25)
        XCTAssertTrue(slide.update(source: .zero, destination: partial))
        XCTAssertEqual(SkyLight.shared.isWindowOrderedIn(UInt32(id)), false)
        let deadline = ContinuousClock.now + .milliseconds(150)
        while parks.owns(member.token), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(4))
            XCTAssertTrue(slide.update(source: .zero, destination: partial))
        }
        XCTAssertFalse(parks.owns(member.token))
        let expected = ScreenCoordinateSpace.toWindowServer(rect: layout.offsetBy(dx: 0, dy: partial.dy)).origin
        XCTAssertEqual(SkyLight.shared.currentWindowBounds(UInt32(id))?.origin,
                       CGPoint(x: expected.x.rounded(), y: expected.y.rounded()))
        XCTAssertTrue(slide.update(source: .zero, destination: away))
        XCTAssertTrue(slide.isHoldingOffscreen(member.token))
        XCTAssertEqual(SkyLight.shared.isWindowOrderedIn(UInt32(id)), false)
    }

    func testWindowWithExistingTranslationDoesNotDisableOtherWindowsSlide() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OMNIWM_LIVE_CHECKS"] == "1")
        try XCTSkipUnless(omniwm_dock_slide_available())
        _ = NSApplication.shared
        let display = try XCTUnwrap(NSScreen.main).frame
        let frame = CGRect(x: display.midX, y: display.midY, width: 256, height: 256)
        let panels = (0..<2).map { _ in
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.orderFrontRegardless()
            return panel
        }
        defer { for panel in panels { panel.orderOut(nil) } }
        try await Task.sleep(for: .milliseconds(100))
        let foreignID = UInt32(panels[0].windowNumber)
        let base = ScreenCoordinateSpace.toWindowServer(rect: frame)
        let translated = CGPoint(x: base.minX - 100, y: base.minY)
        var move = OmniWMDockSlideMove(window: foreignID, baseWidth: 256, baseHeight: 256,
                                       target: translated, resetFirst: false, apply: true)
        XCTAssertTrue(omniwm_dock_slide_submit(&move, 1))
        defer { _ = omniwm_dock_slide_restore_translation(foreignID) }

        let members = panels.enumerated().map { index, panel in
            LiveWorkspaceSlide.Member(token: .init(pid: getpid(), windowId: panel.windowNumber),
                                      window: AXWindowRef(element: AXUIElementCreateApplication(getpid()), windowId: panel.windowNumber),
                                      layout: frame, original: frame, parkOrigin: frame.origin,
                                      incoming: index == 1)
        }
        let slide = LiveWorkspaceSlide(members: members, viewport: display, dockDisplay: display)
        XCTAssertTrue(slide.followsDisplayLink)
        defer { _ = slide.restore(keepingIncomingPlacement: false) { _ in XCTFail("unexpected park") } }
        XCTAssertTrue(slide.update(source: .zero, destination: CGVector(dx: 0, dy: 40)))
        XCTAssertFalse(slide.ownsTranslation(for: Int(foreignID)))
        XCTAssertTrue(slide.ownsTranslation(for: panels[1].windowNumber))
        var bounds = CGRect.zero
        var matrix = CGAffineTransform.identity
        XCTAssertTrue(omniwm_dock_slide_geometry(foreignID, &bounds, &matrix))
        XCTAssertTrue(omniwm_dock_slide_at_position(matrix, translated))
    }

    func testParkedWindowsFollowAndLandWithDelayedPhysicalMoves() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OMNIWM_LIVE_CHECKS"] == "1")
        try XCTSkipUnless(omniwm_dock_slide_available())
        _ = NSApplication.shared
        XCTAssertFalse(NSScreen.screens.isEmpty)
        for screen in NSScreen.screens {
            try await checkParkedWindows(on: screen.frame)
        }
    }

    private func checkParkedWindows(on display: CGRect) async throws {
        let size = CGSize(width: 512, height: 512)
        func parkedOrigin(for frame: CGRect) -> CGPoint {
            CGPoint(x: display.maxX - 1, y: frame.minY)
        }
        let slots = [display.minX - 140, display.minX + 160, display.midX - 256,
                     display.midX, display.maxX - 670, display.maxX - 440]
        var frames = slots.map { CGRect(origin: CGPoint(x: $0, y: display.midY - size.height / 2), size: size) }
        if display.width >= 7680, display.height >= 2160 {
            frames[3] = CGRect(x: display.midX, y: display.minY + 8, width: 3832, height: 2116)
        }
        let panels = (0..<(2 * frames.count)).map { index in
            let layout = frames[index % frames.count]
            let frame = index < frames.count ? layout : CGRect(origin: parkedOrigin(for: layout), size: layout.size)
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.level = .floating
            panel.orderFrontRegardless()
            return panel
        }
        defer { for panel in panels { panel.orderOut(nil) } }
        try await Task.sleep(for: .milliseconds(100))
        let byId = Dictionary(uniqueKeysWithValues: panels.map { ($0.windowNumber, $0) })
        let element = AXUIElementCreateApplication(getpid())
        func drawingOrigin(_ id: Int) throws -> CGPoint {
            var base = CGRect.zero
            var matrix = CGAffineTransform.identity
            guard omniwm_dock_slide_geometry(UInt32(id), &base, &matrix) else {
                throw NSError(domain: "Missing test window", code: id)
            }
            XCTAssertEqual(base.size, byId[id]?.frame.size)
            XCTAssertEqual(matrix.a, 1)
            XCTAssertEqual(matrix.d, 1)
            return CGPoint(x: -matrix.tx, y: -matrix.ty)
        }

        var showingFirst = true
        for turn in 0..<12 {
            let commits = turn % 3 != 1
            let members: [LiveWorkspaceSlide.Member] = panels.enumerated().map { index, panel in
                let incoming = (index >= frames.count) == showingFirst
                let layout = frames[index % frames.count]
                return .init(token: WindowToken(pid: getpid(), windowId: panel.windowNumber),
                             window: AXWindowRef(element: element, windowId: panel.windowNumber),
                             layout: layout, original: panel.frame, parkOrigin: parkedOrigin(for: layout),
                             incoming: incoming)
            }
            // The app owns its test panels. Reproduce the observed AX acknowledgement
            // before the new physical position is published by WindowServer.
            var pending: [Int: Task<Void, Never>] = [:]
            var placed: Set<Int> = []
            let quickCancel = turn == 4 || turn == 10
            let delay = quickCancel ? 50 : [0, 8, 50][turn % 3]
            let slide = LiveWorkspaceSlide(members: members, viewport: display, dockDisplay: display) { member, frame, verify in
                let id = member.window.windowId
                pending[id]?.cancel()
                if verify {
                    byId[id]?.setFrameOrigin(frame.origin)
                } else {
                    pending[id] = Task {
                        do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                        byId[id]?.setFrameOrigin(frame.origin)
                        placed.insert(id)
                    }
                }
                return true
            }
            guard slide.followsDisplayLink else {
                for panel in panels {
                    var base = CGRect.zero
                    var matrix = CGAffineTransform.identity
                    let readable = omniwm_dock_slide_geometry(UInt32(panel.windowNumber), &base, &matrix)
                    XCTFail("Unavailable compositor for panel \(panel.windowNumber), read=\(readable), base=\(base), transform=\(matrix)")
                }
                return
            }
            let direction: CGFloat = showingFirst ? 1 : -1
            let stride = display.height * 1.1
            if !quickCancel {
                let initial = CGVector(dx: 0, dy: -direction * stride)
                let deadline = ContinuousClock.now + .seconds(1)
                repeat {
                    XCTAssertTrue(slide.update(source: .zero, destination: initial))
                    if slide.isStaging { try await Task.sleep(for: .milliseconds(8)) }
                } while slide.isStaging && ContinuousClock.now < deadline
                XCTAssertFalse(slide.isStaging)
                for member in members where !member.incoming {
                    XCTAssertEqual(try drawingOrigin(member.window.windowId),
                                   ScreenCoordinateSpace.toWindowServer(rect: member.original).origin)
                }
            }
            let samples: [CGFloat]
            if commits { samples = [0.06, 0.25, 0.43, 0.6, 0.8, 0.94, 0.998] }
            else if quickCancel { samples = [0.1] }
            else { samples = [0.1, 0.34, 0.62, 0.46, 0.2, 0.03, 0] }
            for (index, progress) in samples.enumerated() {
                let placedBeforeUpdate = placed
                let source = CGVector(dx: 0, dy: direction * progress * stride)
                let destination = CGVector(dx: 0, dy: direction * (progress - 1) * stride)
                let updated = slide.update(source: source, destination: destination)
                XCTAssertTrue(updated, "turn \(turn), sample \(index)")
                try await Task.sleep(for: .milliseconds(12))
                if updated {
                    for member in members {
                        let offset = member.incoming ? destination : source
                        let projected = member.layout.offsetBy(dx: offset.dx, dy: offset.dy)
                        guard projected.intersects(display) else { continue }
                        let drawing = try drawingOrigin(member.window.windowId)
                        let target = ScreenCoordinateSpace.toWindowServer(rect: projected).origin
                        let drawingFrame = CGRect(origin: drawing, size: member.layout.size)
                        // A staging move that runs during the sleep below is
                        // picked up by the following display tick.
                        let waitingForApp = pending[member.window.windowId] != nil &&
                            !placedBeforeUpdate.contains(member.window.windowId)
                        if waitingForApp, !drawingFrame.intersects(ScreenCoordinateSpace.toWindowServer(rect: display)) { continue }
                        XCTAssertEqual(drawing.x, target.x, accuracy: 1)
                        XCTAssertEqual(drawing.y, target.y, accuracy: 1,
                                       "display \(display), turn \(turn), sample \(index), incoming \(member.incoming)")
                    }
                }
            }
            if commits {
                let task = try XCTUnwrap(slide.beginLanding())
                for member in members {
                    byId[member.window.windowId]?.setFrameOrigin(member.incoming ? member.layout.origin : member.parkOrigin)
                }
                for _ in 0..<10 {
                    for member in members where member.incoming {
                        let drawing = try drawingOrigin(member.window.windowId)
                        XCTAssertEqual(drawing.x, member.layout.minX, accuracy: 1, "incoming column moved at landing")
                    }
                    try await Task.sleep(for: .milliseconds(1))
                }
                await task.value
                showingFirst.toggle()
            }
            XCTAssertTrue(slide.restore(keepingIncomingPlacement: commits) { _ in XCTFail("repark failed") }.isEmpty)
            try await Task.sleep(for: .milliseconds(12))
            for (index, panel) in panels.enumerated() {
                let layout = frames[index % frames.count]
                let expected = (index < frames.count) == showingFirst ? layout.origin : parkedOrigin(for: layout)
                XCTAssertEqual(panel.frame.origin, expected)
                let drawing = try drawingOrigin(panel.windowNumber)
                let physical = ScreenCoordinateSpace.toWindowServer(rect: panel.frame).origin
                XCTAssertEqual(drawing.x, physical.x, accuracy: 1)
                XCTAssertEqual(drawing.y, physical.y, accuracy: 1)
            }
        }
    }
}
