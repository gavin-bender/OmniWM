// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Carbon
@testable import OmniWM
@testable import OmniWMCtl
import OmniWMIPC
import XCTest

@MainActor
final class WindowSwitcherControllerTests: XCTestCase {
    func testWindowOrderControlsDisplayedCardsAndCyclingWithinEachScope() throws {
        for order in [WindowSwitcherOrder.omniLayout, .lastUsed] {
            for scope in WindowSwitcherScope.allCases {
                let fixture = try makePresentationFixture(windowCount: 3)
                defer {
                    fixture.switcher.shutdown()
                    fixture.driver.finish()
                    fixture.controller.layoutRefreshController.resetState()
                    fixture.controller.surfaceReconciler.cleanup()
                }
                let manager = fixture.controller.workspaceManager
                let workspaceId = try XCTUnwrap(manager.workspaceId(for: "1", createIfMissing: false))
                let otherWorkspaceId = try XCTUnwrap(WindowAdmissionTestSupport.workspace(
                    named: "2", layoutType: .niri, controller: fixture.controller
                ))
                let otherToken = WindowToken(pid: 81_001, windowId: 81_104)
                _ = WindowAdmissionTestSupport.track(otherToken, in: otherWorkspaceId, controller: fixture.controller)
                manager.setManagedFocus(fixture.tokens[1], in: workspaceId)
                manager.setManagedFocus(otherToken, in: otherWorkspaceId)
                manager.setManagedFocus(fixture.tokens[2], in: workspaceId)
                manager.setManagedFocus(fixture.tokens[0], in: workspaceId)
                fixture.controller.settings.windowSwitcher.order = order

                fixture.switcher.handle(.begin(reverse: false, scope: scope))

                let panel = try XCTUnwrap(fixture.registry.visibleWindows().first as? WindowSwitcherPanel)
                let content = try XCTUnwrap(panel.contentView)
                let expected: [WindowToken]
                switch order {
                case .omniLayout:
                    expected = fixture.tokens + (scope == .allWorkspaces ? [otherToken] : [])
                case .lastUsed:
                    expected = [fixture.tokens[0], fixture.tokens[2]]
                        + (scope == .allWorkspaces ? [otherToken] : []) + [fixture.tokens[1]]
                }
                XCTAssertEqual(tiles(in: content).map(\.handle.id), expected)
                XCTAssertEqual(
                    tiles(in: content).filter { $0.layer?.borderWidth == WindowSwitcherTile.selectedBorderWidth }
                        .map(\.handle.id),
                    [fixture.tokens[2]]
                )

                fixture.switcher.handle(.cycle(reverse: false))

                let selectedIndex = try XCTUnwrap(expected.firstIndex(of: fixture.tokens[2]))
                XCTAssertEqual(
                    tiles(in: content).filter { $0.layer?.borderWidth == WindowSwitcherTile.selectedBorderWidth }
                        .map(\.handle.id),
                    [expected[(selectedIndex + 1) % expected.count]]
                )
                XCTAssertEqual(manager.nativeManagedFocusToken, fixture.tokens[0])
            }
        }
    }

    func testQuitTargetsSelectedApplicationWithoutChangingFocus() throws {
        var quitRequests: [pid_t] = []
        let fixture = try makePresentationFixture(windowCount: 1, requestApplicationQuit: {
            quitRequests.append($0)
            return true
        })
        defer { fixture.close() }
        let manager = fixture.controller.workspaceManager
        let current = fixture.tokens[0]
        let workspaceId = try XCTUnwrap(manager.workspace(for: current))
        let otherApp = WindowToken(pid: 81_002, windowId: 81_102)
        _ = WindowAdmissionTestSupport.track(otherApp, in: workspaceId, controller: fixture.controller)

        fixture.switcher.handle(.quit)
        fixture.switcher.handle(.begin(reverse: false, scope: .activeWorkspace), generation: 2)
        XCTAssertEqual(try fixture.selectedTokens(), [otherApp])
        fixture.switcher.handle(.quit, generation: 1)
        XCTAssertTrue(quitRequests.isEmpty)

        fixture.switcher.handle(.quit, generation: 2)
        XCTAssertEqual(quitRequests, [otherApp.pid])
        XCTAssertEqual(try fixture.selectedTokens(), [otherApp])
        XCTAssertEqual(fixture.focusTarget, current)
    }

    func testWindowRemovalRefreshesOpenSwitcherWithoutAFocusChange() async throws {
        let fixture = try makePresentationFixture(windowCount: 1)
        defer { fixture.close() }
        let manager = fixture.controller.workspaceManager
        let survivor = fixture.tokens[0]
        let workspaceId = try XCTUnwrap(manager.workspace(for: survivor))
        let departing = (2 ... 3).map { WindowToken(pid: 81_002, windowId: 81_100 + $0) }
        for token in departing {
            _ = WindowAdmissionTestSupport.track(token, in: workspaceId, controller: fixture.controller)
        }
        fixture.switcher.handle(.begin(reverse: false, scope: .activeWorkspace))
        XCTAssertEqual(Set(try fixture.cardTokens()), Set([survivor] + departing))

        XCTAssertEqual(manager.removeWindowsForApp(pid: departing[0].pid), [workspaceId])
        let deadline = ContinuousClock.now + .seconds(failureBound)
        while try fixture.cardTokens().count != 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(fixture.focusTarget, survivor)
        XCTAssertEqual(try fixture.cardTokens(), [survivor])
        XCTAssertEqual(try fixture.selectedTokens(), [survivor])
    }

    func testSingleAndTwoWindowScopesPresentCardsWithoutChangingFocusAndCanCancel() throws {
        for windowCount in [1, 2] {
            for scope in WindowSwitcherScope.allCases {
                for reverse in [false, true] {
                    let fixture = try makePresentationFixture(windowCount: windowCount)
                    defer {
                        fixture.switcher.shutdown()
                        fixture.driver.finish()
                        fixture.controller.layoutRefreshController.resetState()
                        fixture.controller.surfaceReconciler.cleanup()
                    }

                    fixture.switcher.handle(.begin(reverse: reverse, scope: scope))

                    XCTAssertTrue(fixture.switcher.isVisible)
                    XCTAssertEqual(fixture.registry.visibleSurfaceIDs(), ["window-switcher"])
                    let panel = try XCTUnwrap(fixture.registry.visibleWindows().first as? WindowSwitcherPanel)
                    let cards = tiles(in: try XCTUnwrap(panel.contentView))
                    XCTAssertEqual(cards.map(\.handle.id), fixture.tokens)
                    XCTAssertEqual(
                        cards.filter { $0.layer?.borderWidth == WindowSwitcherTile.selectedBorderWidth }
                            .map(\.handle.id),
                        [fixture.tokens[windowCount - 1]]
                    )
                    XCTAssertEqual(fixture.controller.workspaceManager.nativeManagedFocusToken, fixture.tokens[0])

                    fixture.switcher.handle(.cycle(reverse: reverse))
                    XCTAssertTrue(fixture.switcher.isVisible)
                    fixture.switcher.handle(.cancel)

                    XCTAssertFalse(fixture.switcher.isVisible)
                    XCTAssertTrue(fixture.registry.visibleWindows().isEmpty)
                    XCTAssertEqual(fixture.controller.workspaceManager.nativeManagedFocusToken, fixture.tokens[0])
                    XCTAssertNil(fixture.controller.focusPolicyEngine.activeLease)
                }
            }
        }
    }

    func testMinimizedCardSurvivesAnEarlierOrderOutWhileWithdrawnOnlyWindowsStayExcluded() throws {
        let fixture = try makePresentationFixture(windowCount: 3)
        defer { fixture.close() }
        let handler = fixture.controller.axEventHandler
        for token in fixture.tokens.dropFirst() {
            XCTAssertTrue(handler.updateWindowNativeWithdrawalState(true, token: token, requestRefresh: false))
        }
        let minimized = fixture.tokens[1]
        XCTAssertTrue(handler.updateWindowMinimizedState(true, token: minimized, requestRefresh: false))

        fixture.switcher.handle(.begin(reverse: false, scope: .activeWorkspace))

        XCTAssertEqual(try fixture.cardTokens(), Array(fixture.tokens.prefix(2)))
        XCTAssertEqual(try fixture.selectedTokens(), [minimized])
    }

    func testSingleWindowScopeCanExpandToWindowsOnAnotherWorkspace() throws {
        let fixture = try makePresentationFixture(windowCount: 1)
        defer {
            fixture.switcher.shutdown()
            fixture.driver.finish()
            fixture.controller.layoutRefreshController.resetState()
            fixture.controller.surfaceReconciler.cleanup()
        }
        let otherWorkspaceId = try XCTUnwrap(WindowAdmissionTestSupport.workspace(
            named: "2", layoutType: .niri, controller: fixture.controller
        ))
        let otherToken = WindowToken(pid: 81_001, windowId: 81_102)
        _ = WindowAdmissionTestSupport.track(otherToken, in: otherWorkspaceId, controller: fixture.controller)

        fixture.switcher.handle(.begin(reverse: false, scope: .activeWorkspace))

        XCTAssertTrue(fixture.switcher.isVisible)
        let panel = try XCTUnwrap(fixture.registry.visibleWindows().first as? WindowSwitcherPanel)
        XCTAssertEqual(tiles(in: try XCTUnwrap(panel.contentView)).map(\.handle.id), fixture.tokens)

        fixture.switcher.handle(.cycleScope)

        XCTAssertTrue(fixture.switcher.isVisible)
        XCTAssertEqual(
            Set(tiles(in: try XCTUnwrap(panel.contentView)).map(\.handle.id)),
            Set(fixture.tokens + [otherToken])
        )
        XCTAssertEqual(fixture.controller.workspaceManager.nativeManagedFocusToken, fixture.tokens[0])
    }

    func testVisibleWorkspacesScopeListsTheWorkspaceShownOnEachMonitor() throws {
        let fixture = try makePresentationFixture(windowCount: 2, monitorCount: 2)
        defer {
            fixture.switcher.shutdown()
            fixture.driver.finish()
            fixture.controller.layoutRefreshController.resetState()
            fixture.controller.surfaceReconciler.cleanup()
        }
        let manager = fixture.controller.workspaceManager
        let shownId = try showWorkspaceOnSecondMonitor(fixture)
        let hiddenId = try XCTUnwrap(WindowAdmissionTestSupport.workspace(
            named: "3", layoutType: .niri, controller: fixture.controller
        ))
        let shownToken = WindowToken(pid: 81_002, windowId: 81_201)
        let hiddenToken = WindowToken(pid: 81_003, windowId: 81_301)
        _ = WindowAdmissionTestSupport.track(shownToken, in: shownId, controller: fixture.controller)
        _ = WindowAdmissionTestSupport.track(hiddenToken, in: hiddenId, controller: fixture.controller)
        XCTAssertFalse(manager.visibleWorkspaceIds().contains(hiddenId))

        fixture.switcher.handle(.begin(reverse: false, scope: .visibleWorkspaces))

        let panel = try XCTUnwrap(fixture.registry.visibleWindows().first as? WindowSwitcherPanel)
        let cards = tiles(in: try XCTUnwrap(panel.contentView))
        XCTAssertEqual(cards.map(\.handle.id), fixture.tokens + [shownToken])
        let badges = cards.map { $0.subviews.compactMap(\.toolTip).filter { ["1", "Right"].contains($0) } }
        XCTAssertEqual(badges, [["1"], ["1"], ["Right"]])
    }

    func testScopeCycleOffersVisibleWorkspacesOnlyWhenAnotherWorkspaceIsShown() throws {
        for monitorCount in [1, 2] {
            let fixture = try makePresentationFixture(windowCount: 1, monitorCount: monitorCount)
            defer {
                fixture.switcher.shutdown()
                fixture.driver.finish()
                fixture.controller.layoutRefreshController.resetState()
                fixture.controller.surfaceReconciler.cleanup()
            }
            if monitorCount == 2 { _ = try showWorkspaceOnSecondMonitor(fixture) }
            fixture.switcher.handle(.begin(reverse: false, scope: .activeWorkspace))

            let scopes = (0 ..< 3).map { _ in
                fixture.switcher.handle(.cycleScope)
                return fixture.controller.settings.windowSwitcher.scope
            }

            XCTAssertEqual(
                scopes,
                monitorCount == 2
                    ? [.visibleWorkspaces, .allWorkspaces, .activeWorkspace]
                    : [.allWorkspaces, .activeWorkspace, .allWorkspaces],
                "monitors: \(monitorCount)"
            )
        }
    }

    func testVisibleWorkspacesIsOfferedOnlyWhereItAddsToTheActiveWorkspace() throws {
        for opensOnUnassignedMonitor in [true, false] {
            let fixture = try makePresentationFixture(windowCount: 1, monitorCount: 2)
            defer { fixture.close() }

            let controller = fixture.controller
            let manager = controller.workspaceManager
            let primary = fixture.monitors[0]
            let secondary = fixture.monitors[1]
            controller.settings.workspaces.configurations = [
                WorkspaceConfiguration(name: "1", monitorAssignment: .main, layoutType: .niri),
                WorkspaceConfiguration(name: "2", monitorAssignment: .main, layoutType: .niri)
            ]
            manager.applySettings()
            let shownId = try XCTUnwrap(manager.workspaceId(for: "1", createIfMissing: false))
            let hiddenId = try XCTUnwrap(manager.workspaceId(for: "2", createIfMissing: false))
            let hiddenToken = WindowToken(pid: 81_002, windowId: 81_201)
            _ = WindowAdmissionTestSupport.track(hiddenToken, in: hiddenId, controller: controller)

            XCTAssertEqual(manager.visibleWorkspaceId(on: primary.id), shownId)
            XCTAssertNil(manager.visibleWorkspaceId(on: secondary.id))
            XCTAssertEqual(manager.visibleWorkspaceIds(), [shownId])
            if opensOnUnassignedMonitor {
                controller.mouseWarpHandler.notePointerEdgeCrossing(to: secondary.id)
                XCTAssertEqual(controller.monitorForInteraction()?.id, secondary.id)
                XCTAssertNil(controller.activeWorkspace())
            } else {
                XCTAssertEqual(controller.monitorForInteraction()?.id, primary.id)
                XCTAssertEqual(controller.activeWorkspace()?.id, shownId)
            }

            fixture.switcher.handle(.begin(reverse: false, scope: .activeWorkspace))
            XCTAssertEqual(try fixture.cardTokens(), opensOnUnassignedMonitor ? [] : fixture.tokens)
            fixture.switcher.handle(.cycleScope)
            XCTAssertEqual(
                controller.settings.windowSwitcher.scope,
                opensOnUnassignedMonitor ? .visibleWorkspaces : .allWorkspaces
            )
            XCTAssertEqual(
                try fixture.cardTokens(),
                opensOnUnassignedMonitor ? fixture.tokens : fixture.tokens + [hiddenToken]
            )
        }
    }

    func testRememberedVisibleScopeOnOneMonitorOpensThenMovesToAllWorkspaces() throws {
        let fixture = try makePresentationFixture(windowCount: 1)
        defer {
            fixture.switcher.shutdown()
            fixture.driver.finish()
            fixture.controller.layoutRefreshController.resetState()
            fixture.controller.surfaceReconciler.cleanup()
        }
        fixture.controller.settings.windowSwitcher.scope = .visibleWorkspaces

        fixture.switcher.handle(.begin(reverse: false))

        let panel = try XCTUnwrap(fixture.registry.visibleWindows().first as? WindowSwitcherPanel)
        XCTAssertTrue(buttonTitles(in: try XCTUnwrap(panel.contentView)).contains("Visible Workspaces"))

        fixture.switcher.handle(.cycleScope)

        XCTAssertEqual(fixture.controller.settings.windowSwitcher.scope, .allWorkspaces)
        XCTAssertTrue(buttonTitles(in: try XCTUnwrap(panel.contentView)).contains("All Workspaces"))
    }

    func testHiddenSwitcherRefreshDoesNotPinRetainedPreviews() async throws {
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "OmniWMWindowSwitcherControllerTests",
            ownedWindowRegistry: OwnedWindowRegistry()
        )
        controller.settings.windowSwitcher.enabled = true
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let token = controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(81_001), windowId: 81_002),
            pid: 81_001,
            windowId: 81_002,
            to: workspaceId
        )
        let handle = try XCTUnwrap(controller.workspaceManager.handle(for: token))
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(consumer: .windowSwitcher)
        let switcher = WindowSwitcherController(controller: controller, previewCapture: capture)
        defer {
            capture.clear()
            driver.finish()
        }

        capture.reconcile(represented: [handle], visible: [
            OverviewPreviewRequest(handle: handle, pixelWidth: 80, pixelHeight: 60)
        ])
        try await driver.waitForStarts(1)
        driver.completeAllStarts()
        let frame = try makeOverviewPreviewFrame()
        let published = expectation(description: "frame published")
        capture.onPreview = { _, preview in if preview === frame { published.fulfill() } }
        driver.streams[0].output.offer(frame)
        guard await XCTWaiter.fulfillment(of: [published], timeout: failureBound) == .completed else {
            XCTFail("Expected preview publication")
            throw OverviewPreviewTestWaitError.publication
        }
        switcher.dismiss()
        XCTAssertFalse(capture.isPresenting)
        XCTAssertTrue(capture.preview(for: handle) === frame)

        switcher.refreshWindows()
        XCTAssertFalse(capture.isPresenting)
        driver.coordinator.releaseCaches(reason: .memoryPressure)
        XCTAssertEqual(capture.cachedByteCount, 0)
        XCTAssertNil(capture.preview(for: handle))
    }

    func testDisablingSwitcherReleasesItsController() {
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "OmniWMWindowSwitcherControllerTests",
            ownedWindowRegistry: OwnedWindowRegistry()
        )
        controller.settings.windowSwitcher.enabled = true
        _ = controller.windowSwitcherController
        XCTAssertNotNil(controller.windowSwitcherControllerStorage)
        controller.settings.windowSwitcher.enabled = false
        controller.updateWindowSwitcherSettings()
        XCTAssertNil(controller.windowSwitcherControllerStorage)
    }

    func testQueuedBeginAfterDisableDoesNotRecreateController() async {
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "OmniWMWindowSwitcherControllerTests",
            ownedWindowRegistry: OwnedWindowRegistry()
        )
        controller.settings.windowSwitcher.enabled = true
        controller.hotkeys.onWindowSwitcherAction?(.begin(reverse: false), 1)
        controller.settings.windowSwitcher.enabled = false
        controller.updateWindowSwitcherSettings()
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertNil(controller.windowSwitcherControllerStorage)
    }

    func testCommandWithoutHeldModifierSwitchesOnceWithShortcutsAndHotkeysOff() async throws {
        let fixture = try makePresentationFixture(windowCount: 2)
        defer { fixture.close() }
        fixture.controller.hotkeysEnabled = false
        fixture.controller.settings.windowSwitcher.commandTab = .disabled
        fixture.controller.settings.windowSwitcher.optionTab = .disabled
        await fixture.enableFocusNavigation()
        let router = IPCCommandRouter(controller: fixture.controller, sessionToken: "test")

        XCTAssertEqual(router.handle(.init(.windowSwitcher(direction: .previous, scope: nil))), .executed)

        XCTAssertFalse(fixture.switcher.isVisible)
        XCTAssertTrue(fixture.registry.visibleWindows().isEmpty)
        XCTAssertNil(fixture.controller.focusPolicyEngine.activeLease)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(fixture.focusTarget, fixture.tokens[1])
    }

    func testCommandsWhileModifierIsHeldCycleOneSessionAndReleaseCommits() async throws {
        let fixture = try makePresentationFixture(windowCount: 3)
        defer { fixture.close() }
        fixture.modifiers.flags = [.maskControl, .maskShift]
        let otherWorkspaceId = try XCTUnwrap(WindowAdmissionTestSupport.workspace(
            named: "2", layoutType: .niri, controller: fixture.controller
        ))
        let otherToken = WindowToken(pid: 81_001, windowId: 81_104)
        _ = WindowAdmissionTestSupport.track(otherToken, in: otherWorkspaceId, controller: fixture.controller)
        await fixture.enableFocusNavigation()
        let router = IPCCommandRouter(controller: fixture.controller, sessionToken: "test")
        let input = { fixture.controller.hotkeys.windowSwitcherInput }

        XCTAssertEqual(router.handle(.init(.windowSwitcher(direction: .previous, scope: .allWorkspaces))), .executed)
        let generation = input().generation
        XCTAssertTrue(fixture.switcher.isVisible)
        let cards = try fixture.cardTokens()
        XCTAssertEqual(Set(cards), Set(fixture.tokens + [otherToken]))
        XCTAssertEqual(cards.first, fixture.tokens[0])
        XCTAssertEqual(try fixture.selectedTokens(), [cards[cards.count - 1]])

        XCTAssertEqual(router.handle(.init(.windowSwitcher(direction: .previous, scope: .activeWorkspace))), .executed)
        let target = cards[cards.count - 2]
        XCTAssertEqual(input().generation, generation)
        XCTAssertEqual(try fixture.cardTokens(), cards)
        XCTAssertEqual(try fixture.selectedTokens(), [target])
        XCTAssertEqual(fixture.controller.workspaceManager.nativeManagedFocusToken, fixture.tokens[0])

        let release = fixture.controller.hotkeys.windowSwitcherInput.handle(
            type: .flagsChanged, keyCode: kVK_Control, flags: [.maskShift], isRepeat: false, canBegin: false,
            source: .external
        )
        fixture.switcher.handle(try XCTUnwrap(release.action), generation: generation)

        XCTAssertFalse(fixture.switcher.isVisible)
        XCTAssertFalse(input().isActive)
        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertNotEqual(target, fixture.tokens[0])
        XCTAssertEqual(fixture.focusTarget, target)
    }

    func testCommandIsIgnoredWhileTheSwitcherIsDisabled() throws {
        let fixture = try makePresentationFixture(windowCount: 2)
        defer { fixture.close() }
        fixture.controller.settings.windowSwitcher.enabled = false
        let router = IPCCommandRouter(controller: fixture.controller, sessionToken: "test")

        XCTAssertEqual(router.handle(.init(.windowSwitcher(direction: .next, scope: nil))), .ignoredDisabled)

        XCTAssertFalse(fixture.switcher.isVisible)
        XCTAssertEqual(fixture.focusTarget, fixture.tokens[0])
    }

    func testCommandSwitchesOnceWhenTheReleaseCannotBeWatched() async throws {
        for (tapAvailable, releasesWhenArmed) in [(false, false), (true, true)] {
            let fixture = try makePresentationFixture(windowCount: 2)
            defer { fixture.close() }
            fixture.modifiers.flags = [.maskAlternate]
            fixture.modifiers.tapAvailable = tapAvailable
            fixture.modifiers.releasesWhenArmed = releasesWhenArmed
            await fixture.enableFocusNavigation()
            let router = IPCCommandRouter(controller: fixture.controller, sessionToken: "test")

            XCTAssertEqual(router.handle(.init(.windowSwitcher(direction: .next, scope: nil))), .executed)

            let label = tapAvailable ? "released before the tap was armed" : "no tap"
            XCTAssertFalse(fixture.switcher.isVisible, label)
            XCTAssertFalse(fixture.controller.hotkeys.windowSwitcherInput.isActive, label)
            await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
            XCTAssertEqual(fixture.focusTarget, fixture.tokens[1], label)
        }
    }

    func testParallelGridsShareControlSelectionAndWaitForRestorationBeforeFocusing() async throws {
        let builtIn = StagePreviewSpy()
        let external = StagePreviewSpy()
        let fixture = try makePresentationFixture(windowCount: 2, monitorCount: 2, presenters: [builtIn, external])
        defer { fixture.close() }
        let other = try addParallelWindow(to: fixture)
        await fixture.enableFocusNavigation()
        fixture.modifiers.flags = .maskControl
        _ = fixture.switcher.advanceFromAutomation(reverse: true, scope: .visibleWorkspaces)
        try await waitForSwitcher { builtIn.borrowed.count == 2 && external.borrowed == [other] }
        XCTAssertEqual(Set(fixture.registry.visibleSurfaceIDs()), Set(fixture.monitors.map { "window-switcher-\($0.displayId)" }))
        XCTAssertEqual(builtIn.borrowed, fixture.tokens)
        XCTAssertEqual(fixture.selectedStageTokens(), [other])

        fixture.switcher.handle(.cycle(reverse: false))
        XCTAssertEqual(fixture.selectedStageTokens(), [fixture.tokens[0]])
        fixture.switcher.handle(.cycle(reverse: true))
        XCTAssertEqual(fixture.selectedStageTokens(), [other])

        // AppKit can order a stage out before the display-change event arrives.
        let externalStage = try XCTUnwrap(fixture.registry.visibleWindows().first {
            $0.frame == fixture.monitors[1].frame
        })
        externalStage.orderOut(nil)
        XCTAssertEqual(external.borrowed, [other])
        builtIn.delayRestoration = true
        try releaseControl(in: fixture)
        try await waitForSwitcher { builtIn.hasPendingRestoration && external.borrowed.isEmpty }
        XCTAssertEqual(fixture.focusTarget, fixture.tokens[0])
        builtIn.hasPendingRestoration = false
        try await waitForSwitcher { fixture.focusTarget == other }
    }

    func testEscapeAndDisplayDisconnectRestoreBothGridsWithoutFocusing() async throws {
        let builtIn = StagePreviewSpy()
        let external = StagePreviewSpy()
        let fixture = try makePresentationFixture(windowCount: 2, monitorCount: 2, presenters: [builtIn, external])
        defer { fixture.close() }
        let other = try addParallelWindow(to: fixture)
        for unplug in [false, true] {
            fixture.modifiers.flags = .maskControl
            _ = fixture.switcher.advanceFromAutomation(reverse: true, scope: .visibleWorkspaces)
            try await waitForSwitcher { builtIn.borrowed.count == 2 && external.borrowed == [other] }
            if unplug {
                let remainingMonitor = fixture.monitors[0]
                let lifecycle = fixture.controller.serviceLifecycleManager
                lifecycle.monitorConfiguration.currentMonitorsProvider = { [remainingMonitor] }
                lifecycle.monitorConfiguration.handle(.disconnected(fixture.monitors[1].id))
                XCTAssertTrue(builtIn.borrowed.isEmpty && external.borrowed.isEmpty)
            } else {
                let input = fixture.controller.hotkeys.windowSwitcherInput.handle(
                    type: .keyDown, keyCode: kVK_Escape, flags: .maskControl, isRepeat: false, canBegin: true, source: .external
                )
                fixture.switcher.handle(try XCTUnwrap(input.action))
            }
            try await waitForSwitcher { fixture.registry.visibleWindows().isEmpty }
            XCTAssertTrue(builtIn.borrowed.isEmpty && external.borrowed.isEmpty)
            XCTAssertFalse(fixture.switcher.isVisible)
            XCTAssertFalse(fixture.controller.hotkeys.windowSwitcherInput.isActive)
            XCTAssertEqual(fixture.focusTarget, fixture.tokens[0])
        }
    }

    func testParallelGridsPreferenceAppliesToTheNextSessionWithoutChangingScope() async throws {
        let builtIn = StagePreviewSpy()
        let external = StagePreviewSpy()
        let fixture = try makePresentationFixture(windowCount: 2, monitorCount: 2, presenters: [builtIn, external])
        defer { fixture.close() }
        let other = try addParallelWindow(to: fixture)
        let settings = fixture.controller.settings.windowSwitcher
        settings.parallelGrids = false
        fixture.switcher.handle(.begin(reverse: true, scope: .visibleWorkspaces))
        try await waitForSwitcher { builtIn.borrowed.count == 3 }
        XCTAssertEqual(fixture.registry.visibleWindows().map(\.frame), [fixture.monitors[0].frame])
        XCTAssertEqual(builtIn.borrowed, fixture.tokens + [other])
        XCTAssertEqual(fixture.selectedStageTokens(), [other])

        settings.parallelGrids = true
        fixture.switcher.handle(.cycle(reverse: false))
        XCTAssertEqual(fixture.registry.visibleWindows().count, 1)
        XCTAssertEqual(fixture.selectedStageTokens(), [fixture.tokens[0]])
        fixture.switcher.dismiss()
        fixture.switcher.handle(.begin(reverse: true, scope: .visibleWorkspaces))
        try await waitForSwitcher { builtIn.borrowed.count == 2 && external.borrowed == [other] }
        XCTAssertEqual(fixture.registry.visibleWindows().count, 2)
        XCTAssertEqual(fixture.selectedStageTokens(), [other])
    }

    private func addParallelWindow(to fixture: PresentationFixture) throws -> WindowToken {
        let workspace = try showWorkspaceOnSecondMonitor(fixture)
        let token = WindowToken(pid: 81_002, windowId: 81_201)
        _ = WindowAdmissionTestSupport.track(token, in: workspace, controller: fixture.controller)
        return token
    }

    private func releaseControl(in fixture: PresentationFixture) throws {
        let hotkeys = fixture.controller.hotkeys
        let generation = hotkeys.windowSwitcherInput.generation
        let release = hotkeys.windowSwitcherInput.handle(
            type: .flagsChanged, keyCode: kVK_Control, flags: [], isRepeat: false, canBegin: true, source: .external
        )
        fixture.switcher.handle(try XCTUnwrap(release.action), generation: generation)
    }

    private func waitForSwitcher(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        _ = try XCTUnwrap(condition() ? true : nil)
    }

    private final class StagePreviewSpy: WindowSwitcherStagePresenting {
        var onReveal: ((Set<UInt32>) -> Void)?
        var borrowed: [WindowToken] = []
        var delayRestoration = false
        var hasPendingRestoration = false

        func sourceFrame(_ handle: WindowHandle, in screen: CGRect) -> CGRect? { nil }
        func present(in window: NSWindow, tiles: [(WindowHandle, CGRect)]) { borrowed = tiles.map { $0.0.id } }
        func seal() {}
        func stop() {
            if !borrowed.isEmpty { hasPendingRestoration = delayRestoration }
            borrowed = []
        }

        func waitForRestoration() async {
            while hasPendingRestoration && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
        }
    }

    func testModifierReleaseCommitsBeforeAQueuedCommandCanAdvanceTheOldSession() async throws {
        let fixture = try makePresentationFixture(windowCount: 3)
        defer { fixture.close() }
        let controller = fixture.controller
        let hiddenWorkspace = try XCTUnwrap(WindowAdmissionTestSupport.workspace(
            named: "2", layoutType: .niri, controller: controller
        ))
        let hiddenWindow = WindowToken(pid: 81_002, windowId: 81_201)
        _ = WindowAdmissionTestSupport.track(hiddenWindow, in: hiddenWorkspace, controller: controller)
        await fixture.enableFocusNavigation()
        controller.eventIntake.open(sink: controller.eventInterpreter)
        defer { controller.eventIntake.close() }
        fixture.modifiers.flags = .maskControl
        let router = IPCCommandRouter(controller: controller, sessionToken: "test")
        XCTAssertEqual(router.handle(.init(.windowSwitcher(direction: .next, scope: .activeWorkspace))), .executed)
        let committed = try XCTUnwrap(fixture.selectedTokens().first)
        let generation = controller.hotkeys.windowSwitcherInput.generation

        let release = try XCTUnwrap(CGEvent(source: nil))
        release.type = .flagsChanged
        release.setIntegerValueField(.keyboardEventKeycode, value: Int64(kVK_Control))
        release.flags = []
        fixture.modifiers.flags = []
        XCTAssertFalse(controller.hotkeys.handleWindowSwitcherEvent(
            type: .flagsChanged,
            event: release,
            source: .external
        ))
        XCTAssertTrue(fixture.switcher.isVisible)

        let next = IPCCommandIntake(perform: { controller in
            XCTAssertFalse(controller.windowSwitcherController.isVisible)
            fixture.modifiers.flags = .maskAlternate
            return IPCCommandRouter(controller: controller, sessionToken: "test")
                .handle(.init(.windowSwitcher(direction: .next, scope: .allWorkspaces)))
        }, completion: { XCTAssertEqual($0, .executed) })
        XCTAssertTrue(controller.eventIntake.enqueue(.ipcCommand(next)))
        controller.eventIntake.drainNow()

        XCTAssertTrue(fixture.switcher.isVisible)
        XCTAssertNotEqual(controller.hotkeys.windowSwitcherInput.generation, generation)
        XCTAssertEqual(Set(try fixture.cardTokens()), Set(fixture.tokens + [hiddenWindow]))
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)
        XCTAssertEqual(fixture.focusTarget, committed)
    }

    func testOneShotCommandInAnEmptyWorkspaceReturnsNotFoundThroughIPC() async throws {
        let fixture = try makePresentationFixture(windowCount: 1)
        defer { fixture.close() }
        let controller = fixture.controller
        let window = fixture.tokens[0]
        _ = controller.workspaceManager.removeWindow(pid: window.pid, windowId: window.windowId)
        let focusBefore = fixture.focusTarget
        let bridge = IPCApplicationBridge(
            controller: controller, sessionToken: "test", authorizationToken: "test"
        )
        let response = await bridge.response(for: IPCRequest(
            id: "test", command: .init(.windowSwitcher(direction: .next, scope: .activeWorkspace)),
            authorizationToken: "test"
        ))

        XCTAssertFalse(response.ok)
        XCTAssertEqual(response.code, .notFound)
        XCTAssertNotEqual(CLIRenderer.exitCode(for: response), .success)
        XCTAssertFalse(fixture.switcher.isVisible)
        XCTAssertTrue(fixture.registry.visibleWindows().isEmpty)
        XCTAssertEqual(fixture.focusTarget, focusBefore)
    }

    func testOneShotCommandWithOnlyTheFocusedWindowReturnsNoChange() throws {
        let fixture = try makePresentationFixture(windowCount: 1)
        defer { fixture.close() }
        let router = IPCCommandRouter(controller: fixture.controller, sessionToken: "test")

        XCTAssertEqual(router.handle(.init(.windowSwitcher(direction: .next, scope: .activeWorkspace))), .noChange)
        XCTAssertFalse(fixture.switcher.isVisible)
        XCTAssertEqual(fixture.focusTarget, fixture.tokens[0])
    }

    func testCommandWhileLockedReturnsIgnoredDisabled() throws {
        let fixture = try makePresentationFixture(windowCount: 2)
        defer { fixture.close() }
        fixture.controller.isLockScreenActive = true
        fixture.modifiers.flags = .maskControl
        let router = IPCCommandRouter(controller: fixture.controller, sessionToken: "test")

        XCTAssertEqual(router.handle(.init(.windowSwitcher(direction: .next, scope: nil))), .ignoredDisabled)
        XCTAssertFalse(fixture.controller.hotkeys.windowSwitcherInput.isActive)
        XCTAssertFalse(fixture.switcher.isVisible)
        XCTAssertEqual(fixture.focusTarget, fixture.tokens[0])
    }

    func testCommandWhileTheCommandPaletteIsOpenReturnsNoChange() throws {
        let fixture = try makePresentationFixture(windowCount: 2)
        defer { fixture.close() }
        let controller = fixture.controller
        let palette = CommandPaletteFocusFixture()
        defer { palette.cleanup() }
        controller.commandPaletteController = palette.palette
        palette.palette.show(wmController: controller, mode: .windows)
        defer { palette.palette.dismiss(reason: .cancel) }
        XCTAssertTrue(palette.palette.isVisible)
        fixture.modifiers.flags = .maskAlternate
        let router = IPCCommandRouter(controller: controller, sessionToken: "test")

        XCTAssertEqual(router.handle(.init(.windowSwitcher(direction: .next, scope: nil))), .noChange)
        XCTAssertFalse(controller.hotkeys.windowSwitcherInput.isActive)
        XCTAssertFalse(fixture.switcher.isVisible)
        XCTAssertEqual(fixture.focusTarget, fixture.tokens[0])
    }

    private final class ModifierState {
        var flags: CGEventFlags = []
        var tapAvailable = true
        var releasesWhenArmed = false
    }

    @MainActor
    private struct PresentationFixture {
        let controller: WMController
        let switcher: WindowSwitcherController
        let registry: OwnedWindowRegistry
        let driver: OverviewPreviewTestDriver
        let tokens: [WindowToken]
        let monitors: [Monitor]
        let modifiers: ModifierState

        var focusTarget: WindowToken? {
            controller.workspaceManager.pendingFocusedToken ?? controller.workspaceManager.nativeManagedFocusToken
        }

        func cardTokens() throws -> [WindowToken] {
            try cards().map(\.handle.id)
        }

        func selectedTokens() throws -> [WindowToken] {
            try cards().filter { $0.layer?.borderWidth == WindowSwitcherTile.selectedBorderWidth }.map(\.handle.id)
        }

        func selectedStageTokens() -> [WindowToken] {
            registry.visibleWindows().flatMap { window in
                window.contentView?.subviews.compactMap { $0 as? WindowSwitcherStageCard } ?? []
            }.filter { $0.isAccessibilitySelected() }.map(\.item.handle.id)
        }

        func enableFocusNavigation() async {
            controller.niriLayoutHandler.enableNiriLayout()
            await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)
        }

        func close() {
            switcher.shutdown()
            driver.finish()
            controller.layoutRefreshController.resetState()
            controller.surfaceReconciler.cleanup()
        }

        private func cards() throws -> [WindowSwitcherTile] {
            let panel = try XCTUnwrap(registry.visibleWindows().first as? WindowSwitcherPanel)
            return Self.tiles(in: try XCTUnwrap(panel.contentView))
        }

        private static func tiles(in view: NSView) -> [WindowSwitcherTile] {
            if let tile = view as? WindowSwitcherTile { return [tile] }
            return view.subviews.flatMap { tiles(in: $0) }
        }
    }

    private func makePresentationFixture(
        windowCount: Int,
        monitorCount: Int = 1,
        presenters: [StagePreviewSpy]? = nil,
        requestApplicationQuit: @escaping (pid_t) -> Bool = { _ in false }
    ) throws -> PresentationFixture {
        let registry = OwnedWindowRegistry(surfaceCoordinator: SurfaceCoordinator())
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "OmniWMWindowSwitcherPresentationTests", ownedWindowRegistry: registry
        )
        controller.settings.windowSwitcher.enabled = true
        let monitors = (0 ..< monitorCount).map { index in
            let frame = CGRect(x: CGFloat(index) * 1200, y: 0, width: 1200, height: 800)
            let displayId = CGDirectDisplayID(81_000 + index)
            return Monitor(
                id: .init(displayId: displayId), displayId: displayId,
                frame: frame, visibleFrame: frame, hasNotch: false, name: "Window Switcher Tests \(index)"
            )
        }
        let monitor = monitors[0]
        controller.workspaceManager.applyMonitorConfigurationChange(monitors)
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        let tokens = (1 ... windowCount).map { WindowToken(pid: 81_001, windowId: 81_100 + $0) }
        for token in tokens {
            _ = WindowAdmissionTestSupport.track(token, in: workspaceId, controller: controller)
        }
        XCTAssertTrue(controller.workspaceManager.confirmManagedFocus(
            tokens[0], in: workspaceId, onMonitor: monitor.id, activateWorkspaceOnMonitor: true
        ))
        controller.commandHandler.frontmostAppPidProvider = { tokens[0].pid }
        controller.commandHandler.frontmostFocusedWindowTokenProvider = { tokens[0] }
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(consumer: .windowSwitcher, hasCaptureAccess: { false })
        let modifiers = ModifierState()
        var remainingPresenters = presenters ?? []
        let switcher = WindowSwitcherController(
            controller: controller,
            previewCapture: presenters == nil ? capture : nil,
            modifierFlags: { modifiers.flags },
            armExternalSession: { hotkeys, flags in
                guard modifiers.tapAvailable else { return nil }
                hotkeys.windowSwitcherInput.beginExternalSession(holding: flags)
                if modifiers.releasesWhenArmed { modifiers.flags = [] }
                return hotkeys.windowSwitcherInput.generation
            },
            requestApplicationQuit: requestApplicationQuit,
            makeStage: { _ in
                WindowSwitcherStage(registry: registry, presenter: remainingPresenters.removeFirst())
            }
        )
        controller.windowSwitcherControllerStorage = switcher
        return PresentationFixture(
            controller: controller, switcher: switcher, registry: registry, driver: driver, tokens: tokens,
            monitors: monitors, modifiers: modifiers
        )
    }

    private func showWorkspaceOnSecondMonitor(_ fixture: PresentationFixture) throws -> WorkspaceDescriptor.ID {
        let manager = fixture.controller.workspaceManager
        let secondMonitor = try XCTUnwrap(fixture.monitors.last)
        fixture.controller.settings.workspaces.configurations.removeAll { $0.name == "6" }
        fixture.controller.settings.workspaces.configurations.append(
            WorkspaceConfiguration(name: "6", displayName: "Right", monitorAssignment: .secondary, layoutType: .niri)
        )
        manager.applySettings()
        let workspaceId = try XCTUnwrap(manager.workspaceId(for: "6", createIfMissing: true))
        XCTAssertEqual(manager.monitorId(for: workspaceId), secondMonitor.id)
        XCTAssertTrue(manager.setActiveWorkspace(workspaceId, on: secondMonitor.id, updateInteractionMonitor: false))
        return workspaceId
    }

    private func tiles(in view: NSView) -> [WindowSwitcherTile] {
        if let tile = view as? WindowSwitcherTile { return [tile] }
        return view.subviews.flatMap { tiles(in: $0) }
    }

    private func buttonTitles(in view: NSView) -> [String] {
        ((view as? NSButton).map { [$0.title] } ?? []) + view.subviews.flatMap { buttonTitles(in: $0) }
    }
}
