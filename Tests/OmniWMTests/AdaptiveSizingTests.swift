// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class AdaptiveSizingTests: XCTestCase {
    private let screen = CGRect(x: -7680, y: 40, width: 7680, height: 2100)
    private let fullHD = AdaptiveWindowSize.fullHD.size
    private let ws = WorkspaceDescriptor.ID()
    private let tokens = (1 ... 10).map { WindowToken(pid: 970, windowId: $0) }

    private func makeDwindle() -> DwindleLayoutEngine {
        let engine = DwindleLayoutEngine()
        engine.settings.adaptiveSizing = true
        engine.settings.adaptiveWindowSize = fullHD
        engine.settings.singleWindowFit = .init(mode: .custom)
        engine.settings.innerGap = 12
        return engine
    }

    func testDisplayEligibilityAndOverrideSerialization() throws {
        XCTAssertFalse(AdaptiveSizing.enabled(width: 3839, override: nil))
        XCTAssertTrue(AdaptiveSizing.enabled(width: 3840, override: nil))
        XCTAssertTrue(AdaptiveSizing.enabled(width: 1500, override: true))
        XCTAssertFalse(AdaptiveSizing.enabled(width: 7680, override: false))
        var row = MonitorGapSettings(monitorName: "Desk")
        XCTAssertFalse(row.hasOverrides)
        row.adaptiveSizing = false
        XCTAssertTrue(row.hasOverrides)
        let saved = try JSONEncoder().encode(row)
        XCTAssertEqual(try JSONDecoder().decode(MonitorGapSettings.self, from: saved).adaptiveSizing, false)
        XCTAssertEqual(AdaptiveSizing.singleWindow(.fullScreen, explicit: true, preferred: fullHD), .fullScreen)
        XCTAssertEqual(AdaptiveSizing.singleWindow(.fullScreen, explicit: false, preferred: fullHD).mode, .custom)
        let custom = SingleWindowFit(mode: .custom, width: 1600, height: 900)
        XCTAssertEqual(AdaptiveSizing.singleWindow(custom, explicit: false, preferred: fullHD), custom)
    }

    func testAdaptiveWindowSizeDefaultsAndRoundTripsThroughSettings() throws {
        let old = Data("return { gaps = { size = 12 } }".utf8)
        var defaults = try SettingsLuauFixture.decode(old)
        XCTAssertEqual(defaults.gaps.adaptiveWindowSize, .qhd)
        XCTAssertEqual(defaults.gaps.size, 12)
        defaults.gaps.adaptiveWindowSize = .fullHD
        let edited = try SettingsLuauFixture.editing(old, to: defaults)
        let settings = GapSettings()
        settings.apply(try SettingsLuauFixture.decode(edited).gaps)
        XCTAssertEqual(settings.adaptiveWindowSize, .fullHD)
        XCTAssertEqual(settings.export(), defaults.gaps)
    }

    func testMonitorOverridesStayLocalAndResetToAuto() throws {
        let settings = GapSettings()
        let wide = Monitor(
            id: Monitor.ID(displayId: 97), displayId: 97, frame: screen, visibleFrame: screen,
            hasNotch: false, name: "Wide"
        )
        let small = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let laptop = Monitor(
            id: Monitor.ID(displayId: 98), displayId: 98, frame: small, visibleFrame: small,
            hasNotch: true, name: "Laptop"
        )
        var row = MonitorGapSettings(monitorName: wide.name, innerGap: 14)
        let old = try JSONDecoder().decode(MonitorGapSettings.self, from: JSONEncoder().encode(row))
        XCTAssertNil(old.adaptiveSizing)
        settings.update(old, for: wide)
        XCTAssertTrue(settings.adaptiveSizing(for: wide))
        XCTAssertFalse(settings.adaptiveSizing(for: laptop))
        row.adaptiveSizing = false
        settings.update(row, for: wide)
        var force = MonitorGapSettings(monitorName: laptop.name)
        force.adaptiveSizing = true
        settings.update(force, for: laptop)
        XCTAssertFalse(settings.adaptiveSizing(for: wide))
        XCTAssertTrue(settings.adaptiveSizing(for: laptop))
        settings.remove(for: wide)
        XCTAssertTrue(settings.adaptiveSizing(for: wide))
        XCTAssertTrue(settings.adaptiveSizing(for: laptop))
    }

    func testImmersiveDwindlePreservesPreferredSizesWhileRemovingGaps() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "AdaptiveImmersive")
        let monitor = Monitor(
            id: .init(displayId: 970_101), displayId: 970_101, frame: screen,
            visibleFrame: screen, hasNotch: false, name: "Adaptive Immersive"
        )
        let preferred = CGSize(width: 2560, height: 1440)
        controller.settings.workspaceBar.enabled = false
        controller.settings.gaps.outerGapLeft = 24
        controller.settings.gaps.outerGapRight = 24
        controller.settings.workspaces.configurations = [
            .init(name: "1", monitorAssignment: .specificDisplay(OutputId(from: monitor)), layoutType: .dwindle)
        ]
        let manager = controller.workspaceManager
        manager.applyMonitorConfigurationChange([monitor])
        manager.applySettings()
        let workspace = try XCTUnwrap(manager.workspaceId(named: "1"))
        XCTAssertTrue(manager.setActiveWorkspace(workspace, on: monitor.id, updateInteractionMonitor: true))
        manager.setGaps(to: 16)

        let engine = DwindleLayoutEngine()
        func frames() -> [WindowToken: CGRect] {
            let snapshot = controller.layoutRefreshController.buildMonitorSnapshot(for: monitor, workspaceId: workspace)
            let resolved = controller.resolvedDwindleSettings(for: monitor, scale: snapshot.scale, workspaceId: workspace)
            let configuration = controller.dwindleLayoutHandler.calculationSettings(resolved, from: engine)
            return engine.calculateLayout(for: workspace, screen: snapshot.workingFrame, calculationSettings: configuration)
        }

        _ = engine.setPreselection(.right, in: workspace)
        _ = engine.addWindow(token: tokens[0], to: workspace, activeWindowFrame: nil)
        XCTAssertEqual(frames()[tokens[0]]?.size, preferred)
        XCTAssertTrue(controller.toggleImmersiveMode())
        XCTAssertEqual(frames()[tokens[0]]?.size, preferred)
        XCTAssertTrue(controller.toggleImmersiveMode())

        let tile = try XCTUnwrap(engine.tile(containing: tokens[0], in: workspace))
        let requested = CGSize(width: 2460, height: 1370)
        tile.setPreferredSize(for: tokens[0], width: requested.width, height: requested.height)
        _ = engine.setPreselection(.right, in: workspace)
        _ = engine.addWindow(token: tokens[1], to: workspace, activeWindowFrame: frames()[tokens[0]])
        let normal = frames()
        let normalLeft = try XCTUnwrap(normal[tokens[0]])
        let normalRight = try XCTUnwrap(normal[tokens[1]])
        XCTAssertEqual(normalLeft.size, requested)
        XCTAssertEqual(normalRight.size, preferred)
        XCTAssertEqual(normalRight.minX - normalLeft.maxX, 16)
        let saved = engine.persistedPlacements(in: workspace)

        XCTAssertTrue(controller.toggleImmersiveMode())
        let immersive = frames()
        let immersiveLeft = try XCTUnwrap(immersive[tokens[0]])
        let immersiveRight = try XCTUnwrap(immersive[tokens[1]])
        XCTAssertEqual(immersiveLeft.size, requested)
        XCTAssertEqual(immersiveRight.size, preferred)
        XCTAssertEqual(immersiveRight.minX, immersiveLeft.maxX)
        XCTAssertEqual(immersiveLeft.union(immersiveRight).midX, screen.midX)
        XCTAssertEqual(engine.persistedPlacements(in: workspace), saved)

        XCTAssertTrue(controller.toggleImmersiveMode())
        XCTAssertEqual(frames(), normal)
    }

    func testDwindleCentersAndFindsRoomBesideFullStack() throws {
        let engine = makeDwindle()
        var frames: [WindowToken: CGRect] = [:]
        for index in 0 ..< 6 {
            if index == 4 { engine.setSelectedNode(engine.findNode(for: tokens[2], in: ws), in: ws) }
            engine.addWindow(token: tokens[index], to: ws, activeWindowFrame: nil)
            frames = engine.calculateLayout(for: ws, screen: screen)
            XCTAssertEqual(frames.count, index + 1)
            let extent = frames.values.reduce(CGRect.null) { $0.union($1) }
            XCTAssertEqual(extent.midX, screen.midX, accuracy: 0.5)
            XCTAssertEqual(extent.midY, screen.midY, accuracy: 0.5)
            for (token, rect) in frames {
                XCTAssertTrue(screen.contains(rect))
                XCTAssertEqual(rect.width, 1920, accuracy: index < 3 ? 0.5 : 16)
                XCTAssertEqual(rect.height, 1080, accuracy: 40)
                for (other, frame) in frames where token != other {
                    XCTAssertFalse(rect.intersects(frame))
                }
            }
            if index == 4 {
                XCTAssertEqual(frames[tokens[2]]?.midX, frames[tokens[4]]?.midX)
                XCTAssertEqual(frames[tokens[1]]?.midY, screen.midY)
            }
        }
        let fifth = try XCTUnwrap(frames[tokens[4]])
        let sixth = try XCTUnwrap(frames[tokens[5]])
        XCTAssertEqual(abs(sixth.midX - fifth.midX), 1920, accuracy: 15)
        XCTAssertEqual(sixth.midY, fifth.midY, accuracy: 1)
        XCTAssertEqual(engine.findGeometricNeighbor(from: tokens[4], direction: .up, in: ws), tokens[2])
    }

    func testExplicitSplitAndFullscreenTakePrecedence() throws {
        let engine = makeDwindle()
        engine.addWindow(token: tokens[0], to: ws, activeWindowFrame: nil)
        _ = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertTrue(engine.setPreselection(.down, in: ws))
        engine.addWindow(token: tokens[1], to: ws, activeWindowFrame: nil)
        let stacked = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(stacked[tokens[1]]?.midX, screen.midX)
        XCTAssertEqual(stacked[tokens[0]]?.midX, screen.midX)
        XCTAssertTrue(engine.toggleFullscreen(for: tokens[1], in: ws))
        let full = screen.insetBy(dx: -8, dy: -8)
        let fullscreen = engine.calculateLayout(for: ws, screen: screen, fullscreenScreen: full)
        XCTAssertEqual(fullscreen[tokens[1]], full)
        _ = engine.toggleFullscreen(for: tokens[1], in: ws)
        XCTAssertEqual(engine.calculateLayout(for: ws, screen: screen), stacked)
    }

    func testCrowdedDwindleReturnsToPreferredSizes() throws {
        let engine = makeDwindle()
        _ = engine.syncWindows(tokens, in: ws, focusedToken: nil, bootstrapScreen: screen)
        let crowded = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(crowded.count, tokens.count)
        for (token, rect) in crowded {
            XCTAssertTrue(screen.contains(rect))
            XCTAssertGreaterThan(rect.width, 0)
            XCTAssertGreaterThan(rect.height, 0)
            for (other, frame) in crowded where other != token { XCTAssertFalse(rect.intersects(frame)) }
        }
        _ = engine.syncWindows(Array(tokens.prefix(2)), in: ws, focusedToken: nil, bootstrapScreen: screen)
        let pair = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(pair[tokens[0]]?.size, fullHD)
        XCTAssertEqual(pair[tokens[1]]?.size, fullHD)
    }

    func testConflictingRestorePathsKeepIndividualSizesWithoutReapplyingThem() throws {
        let engine = makeDwindle()
        let windows = Array(tokens.prefix(4))
        let paths = [[0, 0], [0, 1], [0, 1, 0], [0, 1, 1]]
        var saved: [WindowToken: PersistedDwindlePlacement] = [:]
        for (index, path) in paths.enumerated() {
            saved[windows[index]] = PersistedDwindlePlacement(
                steps: path.map { .init(orientation: .horizontal, ratio: 1, childIndex: $0) },
                memberIndex: 0, isActiveMember: true,
                requestedWidth: index == 0 ? 2044 : nil, requestedHeight: index == 0 ? 1141 : nil
            )
        }
        XCTAssertFalse(engine.restoreInitialPlacements(saved, matching: windows, in: ws))
        _ = engine.syncWindows(windows, in: ws, focusedToken: nil, bootstrapScreen: screen, fallbackPlacements: saved)
        let frames = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(frames[windows[0]]?.size, CGSize(width: 2044, height: 1141))
        XCTAssertEqual(frames.count, 4)
        XCTAssertTrue(engine.interactiveResizeBegin(
            token: windows[0], edges: .top, startLocation: .zero, in: ws, innerGap: 12
        ))
        XCTAssertTrue(engine.interactiveResizeUpdate(currentLocation: CGPoint(x: 0, y: 50)))
        XCTAssertTrue(engine.interactiveResizeEnd())
        _ = engine.syncWindows(windows, in: ws, focusedToken: nil, bootstrapScreen: screen, fallbackPlacements: saved)
        XCTAssertEqual(engine.persistedPlacements(in: ws)[windows[0]]?.requestedHeight, 1191)
    }

    func testFreeEdgesStayAnchoredDuringManagedResizeAndCancelCleanly() throws {
        let engine = makeDwindle()
        _ = engine.syncWindows([tokens[0]], in: ws, focusedToken: nil, bootstrapScreen: screen)
        let initial = try XCTUnwrap(engine.calculateLayout(for: ws, screen: screen)[tokens[0]])
        for edge: ResizeEdge in [.left, .right, .top, .bottom] {
            XCTAssertTrue(engine.interactiveResizeBegin(
                token: tokens[0], edges: edge, startLocation: .zero, in: ws, innerGap: 12
            ))
            for delta: CGFloat in [80, -100, 0, 260] {
                XCTAssertTrue(engine.interactiveResizeUpdate(currentLocation: CGPoint(x: delta, y: delta)))
                let live = try XCTUnwrap(engine.calculateLayout(for: ws, screen: screen)[tokens[0]])
                XCTAssertEqual(live.minX, initial.minX + (edge == .left ? delta : 0))
                XCTAssertEqual(live.maxX, initial.maxX + (edge == .right ? delta : 0))
                XCTAssertEqual(live.minY, initial.minY + (edge == .bottom ? delta : 0))
                XCTAssertEqual(live.maxY, initial.maxY + (edge == .top ? delta : 0))
                let saved = try XCTUnwrap(engine.persistedPlacements(in: ws)[tokens[0]])
                XCTAssertNil(saved.requestedWidth)
                XCTAssertNil(saved.requestedHeight)
            }
            engine.clearInteractiveResize()
            XCTAssertEqual(engine.calculateLayout(for: ws, screen: screen)[tokens[0]], initial)
        }
    }

    func testCornerWithSharedWidthAndFreeHeightTracksBothAxes() throws {
        let engine = makeDwindle()
        _ = engine.syncWindows(Array(tokens.prefix(2)), in: ws, focusedToken: nil, bootstrapScreen: screen)
        let before = engine.calculateLayout(for: ws, screen: screen)
        let left = try XCTUnwrap(before[tokens[0]])
        let right = try XCTUnwrap(before[tokens[1]])
        XCTAssertTrue(engine.interactiveResizeBegin(
            token: tokens[0], edges: [.right, .top], startLocation: .zero, in: ws, innerGap: 12
        ))
        for delta: CGFloat in [75, 150, 100] {
            XCTAssertTrue(engine.interactiveResizeUpdate(currentLocation: CGPoint(x: delta, y: delta)))
            let frames = engine.calculateLayout(for: ws, screen: screen)
            let live = try XCTUnwrap(frames[tokens[0]])
            let neighbor = try XCTUnwrap(frames[tokens[1]])
            XCTAssertEqual(live.minY, left.minY, accuracy: 0.5)
            XCTAssertEqual(live.maxY, left.maxY + delta, accuracy: 0.5)
            XCTAssertEqual(live.maxX, left.maxX + delta, accuracy: 0.5)
            XCTAssertEqual(neighbor.minX, right.minX + delta, accuracy: 0.5)
            XCTAssertEqual(neighbor.maxX, right.maxX, accuracy: 0.5)
            XCTAssertEqual(neighbor.midY, right.midY, accuracy: 0.5)
        }
        XCTAssertTrue(engine.interactiveResizeEnd())
        let settled = try XCTUnwrap(engine.calculateLayout(for: ws, screen: screen)[tokens[0]])
        XCTAssertEqual(settled.midY, screen.midY)
        XCTAssertEqual(settled.height, left.height + 100)
        XCTAssertNotNil(engine.stepLayoutHistory(.undo, in: ws))
        XCTAssertEqual(engine.calculateLayout(for: ws, screen: screen), before)
    }

    func testLoneDwindleDragAndBalance() throws {
        let engine = makeDwindle()
        _ = engine.syncWindows([tokens[0]], in: ws, focusedToken: nil, bootstrapScreen: screen)
        _ = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertTrue(engine.interactiveResizeBegin(
            token: tokens[0], edges: .right, startLocation: .zero, in: ws, innerGap: 12
        ))
        XCTAssertTrue(engine.interactiveResizeUpdate(currentLocation: CGPoint(x: 640, y: 0)))
        XCTAssertTrue(engine.interactiveResizeEnd())
        XCTAssertNotNil(engine.stepLayoutHistory(.undo, in: ws))
        XCTAssertEqual(engine.calculateLayout(for: ws, screen: screen)[tokens[0]]?.size, fullHD)
        XCTAssertNotNil(engine.stepLayoutHistory(.redo, in: ws))
        let wide = CGSize(width: 2560, height: 1080)
        XCTAssertEqual(engine.calculateLayout(for: ws, screen: screen)[tokens[0]], AdaptiveSizing.centered(wide, in: screen))
        _ = engine.syncWindows(Array(tokens.prefix(3)), in: ws, focusedToken: nil, bootstrapScreen: screen)
        let root = try XCTUnwrap(engine.root(for: ws))
        let original = root.splitRatio
        let expanded = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(expanded[tokens[0]]?.size, wide)
        XCTAssertEqual(expanded[tokens[1]]?.size, fullHD)
        XCTAssertEqual(root.splitRatio, original)
        XCTAssertTrue(engine.balanceSizes(in: ws))
        let balanced = engine.calculateLayout(for: ws, screen: screen)
        for rect in balanced.values { XCTAssertEqual(rect.size, fullHD) }
        engine.settings.adaptiveSizing = false
        _ = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(root.resizeRatio, original)
    }

    func testResetDwindleSizeClearsOnlyTheSelectedWindowsPreferences() throws {
        let engine = makeDwindle()
        _ = engine.syncWindows(Array(tokens.prefix(2)), in: ws, focusedToken: nil, bootstrapScreen: screen)
        let first = try XCTUnwrap(engine.tile(containing: tokens[0], in: ws))
        let second = try XCTUnwrap(engine.tile(containing: tokens[1], in: ws))
        first.setPreferredSize(for: tokens[0], width: 2450, height: 1380)
        second.setPreferredSize(for: tokens[1], width: 2050, height: 1150)
        XCTAssertTrue(engine.resetPreferredSize(for: tokens[0], in: ws, tabbedScreen: screen))
        let frames = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(frames[tokens[0]]?.size, fullHD)
        XCTAssertEqual(frames[tokens[1]]?.size, CGSize(width: 2050, height: 1150))
        XCTAssertFalse(engine.resetPreferredSize(for: tokens[0], in: ws, tabbedScreen: screen))
    }

    func testResetTabbedSizeKeepsTheGroupInPlace() throws {
        let engine = makeDwindle()
        engine.selectWorkspaceStyle(tabbed: true, in: ws)
        _ = engine.syncWindows([tokens[0]], in: ws, focusedToken: nil, bootstrapScreen: screen)
        let tile = try XCTUnwrap(engine.tile(containing: tokens[0], in: ws))
        let manual = CGRect(x: -5200, y: 300, width: 2800, height: 1480)
        tile.freeFrame = manual
        XCTAssertTrue(engine.resetPreferredSize(for: tokens[0], in: ws, tabbedScreen: screen))
        let frame = try XCTUnwrap(engine.calculateLayout(for: ws, screen: screen)[tokens[0]])
        XCTAssertEqual(frame.size, fullHD)
        XCTAssertEqual(frame.center, manual.center)
        XCTAssertFalse(engine.resetPreferredSize(for: tokens[0], in: ws, tabbedScreen: screen))
    }

    func testManualSizeFollowsOnlyTheSameWindow() throws {
        let engine = makeDwindle()
        _ = engine.syncWindows(Array(tokens.prefix(2)), in: ws, focusedToken: nil, bootstrapScreen: screen)
        XCTAssertTrue(engine.interactiveResizeBegin(
            token: tokens[0], edges: .left, startLocation: .zero, in: ws, innerGap: 12
        ))
        XCTAssertTrue(engine.interactiveResizeUpdate(currentLocation: CGPoint(x: -640, y: 0)))
        XCTAssertTrue(engine.interactiveResizeEnd())
        XCTAssertTrue(engine.groupWindow(tokens[0], into: tokens[1], in: ws))
        XCTAssertTrue(engine.ungroupWindow(tokens[0], direction: .left, in: ws))
        XCTAssertTrue(engine.rekeyWindow(from: tokens[0], to: tokens[2], in: ws))
        _ = engine.calculateLayout(for: ws, screen: screen)
        engine.addWindow(token: tokens[0], to: ws, activeWindowFrame: nil)
        let frames = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(frames[tokens[2]]?.width, 2560)
        XCTAssertEqual(frames[tokens[0]]?.size, fullHD)
        XCTAssertEqual(frames[tokens[1]]?.size, fullHD)
        let small = CGRect(x: 0, y: 0, width: 5000, height: 1000)
        let compressed = engine.calculateLayout(for: ws, screen: small)
        XCTAssertEqual(compressed[tokens[2]]?.width, 2560)
        XCTAssertEqual(engine.calculateLayout(for: ws, screen: screen), frames)
    }

    func testFixedWindowIsCenteredWithoutStretchingItsNeighbor() throws {
        let engine = makeDwindle()
        let fixed = CGSize(width: 900, height: 600)
        engine.updateWindowConstraints(
            for: tokens[0], constraints: WindowSizeConstraints(minSize: fixed, maxSize: fixed, isFixed: true)
        )
        _ = engine.syncWindows(Array(tokens.prefix(2)), in: ws, focusedToken: nil, bootstrapScreen: screen)
        let frames = engine.calculateLayout(for: ws, screen: screen)
        let first = try XCTUnwrap(frames[tokens[0]])
        let second = try XCTUnwrap(frames[tokens[1]])
        XCTAssertEqual(first.size, fixed)
        XCTAssertEqual(second.size, fullHD)
        XCTAssertEqual(first.midY, second.midY)
        XCTAssertEqual(first.union(second).midX, screen.midX)
    }

    func testManualSplitSurvivesGrowthAndRestore() throws {
        let engine = makeDwindle()
        _ = engine.syncWindows(Array(tokens.prefix(2)), in: ws, focusedToken: nil, bootstrapScreen: screen)
        engine.setSelectedNode(engine.findNode(for: tokens[0], in: ws), in: ws)
        XCTAssertTrue(engine.resizeFocusedWindow(by: 0.25, in: ws))
        let sized = engine.calculateLayout(for: ws, screen: screen)
        let width = try XCTUnwrap(sized[tokens[0]]).width
        XCTAssertGreaterThan(width, 1920)
        engine.addWindow(token: tokens[2], to: ws, activeWindowFrame: nil)
        let expanded = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(try XCTUnwrap(expanded[tokens[0]]).width, width, accuracy: 1)
        _ = engine.calculateLayout(for: ws, screen: CGRect(x: 0, y: 0, width: 3000, height: 1000))
        let placements = engine.persistedPlacements(in: ws)
        let saved = try JSONEncoder().encode(try XCTUnwrap(placements[tokens[0]]))
        XCTAssertEqual(try JSONDecoder().decode(PersistedDwindlePlacement.self, from: saved).requestedWidth, width)
        let restored = makeDwindle()
        XCTAssertTrue(restored.restoreInitialPlacements(placements, matching: Array(tokens.prefix(3)), in: ws))
        let result = restored.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(try XCTUnwrap(result[tokens[0]]).width, width, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(result[tokens[2]]).width, 1920, accuracy: 1)
    }

    func testTabbedFirstPlacementAndExistingGroup() throws {
        let engine = makeDwindle()
        engine.selectWorkspaceStyle(tabbed: true, in: ws)
        _ = engine.syncWindows([tokens[0]], in: ws, focusedToken: nil, bootstrapScreen: screen)
        let initial = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(initial[tokens[0]], AdaptiveSizing.centered(fullHD, in: screen))
        let tile = try XCTUnwrap(engine.findNode(for: tokens[0], in: ws)?.tile)
        engine.settings.adaptiveWindowSize = AdaptiveWindowSize.qhd.size
        let qhd = engine.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(qhd[tokens[0]]?.size, CGSize(width: 2560, height: 1440))
        let moved = CGRect(x: -5400, y: 200, width: 1200, height: 800)
        tile.freeFrame = moved
        XCTAssertEqual(engine.calculateLayout(for: ws, screen: screen)[tokens[0]], moved)
        let small = CGRect(x: 0, y: 0, width: 1000, height: 700)
        engine.relocateTabbedGroups(in: ws, from: screen, to: small)
        let fitted = engine.calculateLayout(for: ws, screen: small)
        XCTAssertEqual(fitted[tokens[0]]?.size, small.size)
        engine.relocateTabbedGroups(in: ws, from: small, to: screen)
        XCTAssertEqual(engine.calculateLayout(for: ws, screen: screen)[tokens[0]]?.size, moved.size)
    }

    func testTabbedGroupKeepsRequestedSizeAcrossTabChangesAndRestore() throws {
        let engine = makeDwindle()
        engine.selectWorkspaceStyle(tabbed: true, in: ws)
        let pair = Array(tokens.prefix(2))
        _ = engine.syncWindows(pair, in: ws, focusedToken: nil, bootstrapScreen: screen)
        engine.synchronizeTabbedGroups(
            tokens: pair, preferred: tokens[0], previousSelection: nil, in: ws, initialFrame: { _ in nil }
        )
        let tile = try XCTUnwrap(engine.tile(containing: tokens[0], in: ws))
        XCTAssertTrue(tile.isGrouped)
        let desired = CGRect(x: -6100, y: 230, width: 2560, height: 1080)
        tile.freeFrame = desired
        let small = CGRect(x: 0, y: 0, width: 1400, height: 800)
        engine.relocateTabbedGroups(in: ws, from: screen, to: small)
        tile.activate(tokens[1])
        let placements = engine.persistedPlacements(in: ws)
        let restored = makeDwindle()
        restored.selectWorkspaceStyle(tabbed: true, in: ws)
        XCTAssertTrue(restored.restoreInitialPlacements(placements, matching: pair, in: ws))
        restored.relocateTabbedGroups(in: ws, from: small, to: screen)
        let frames = restored.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(frames[tokens[1]]?.size, desired.size)
    }

    func testAutomaticTabbedGroupRestoresAtTheCurrentPreferredSize() throws {
        let engine = makeDwindle()
        engine.selectWorkspaceStyle(tabbed: true, in: ws)
        let pair = Array(tokens.prefix(2))
        _ = engine.syncWindows(pair, in: ws, focusedToken: nil, bootstrapScreen: screen)
        engine.synchronizeTabbedGroups(
            tokens: pair, preferred: tokens[1], previousSelection: nil, in: ws, initialFrame: { _ in nil }
        )
        XCTAssertEqual(engine.calculateLayout(for: ws, screen: screen)[tokens[1]]?.size, fullHD)
        let saved = try engine.persistedPlacements(in: ws).mapValues {
            try JSONDecoder().decode(PersistedDwindlePlacement.self, from: JSONEncoder().encode($0))
        }
        let restored = makeDwindle()
        restored.settings.adaptiveWindowSize = AdaptiveWindowSize.qhd.size
        restored.selectWorkspaceStyle(tabbed: true, in: ws)
        XCTAssertTrue(restored.restoreInitialPlacements(saved, matching: pair, in: ws))
        XCTAssertEqual(restored.inactiveGroupTokens(in: ws), [tokens[0]])
        let frames = restored.calculateLayout(for: ws, screen: screen)
        XCTAssertEqual(frames[tokens[1]]?.size, CGSize(width: 2560, height: 1440))
    }

    private func makeNiri(preferred: AdaptiveWindowSize = .fullHD) -> NiriLayoutEngine {
        let engine = NiriLayoutEngine()
        let monitor = Monitor(
            id: Monitor.ID(displayId: 97), displayId: 97, frame: screen, visibleFrame: screen,
            hasNotch: false, name: "Ultrawide"
        )
        engine.syncWorkspaceAssignments([(workspaceId: ws, monitor: monitor)], orientations: [monitor.id: .horizontal])
        var settings = engine.globalResolvedSettings()
        settings.adaptiveSizing = true
        settings.adaptiveWindowSize = preferred.size
        settings.alwaysCenterSingleColumn = true
        settings.singleWindowFit = AdaptiveSizing.singleWindow(.fullScreen, explicit: false, preferred: preferred.size)
        settings.fitsVisibleContainerCount = false
        engine.updateMonitorSettings(settings, for: monitor.id)
        return engine
    }

    func testNiriUsesQHDInBothAxesAndKeepsManualWidth() throws {
        let engine = makeNiri(preferred: .qhd)
        let first = engine.addWindow(token: tokens[0], to: ws, afterSelection: nil)
        let context = NiriInteractionContext(
            workspaceId: ws, motion: .disabled, workingFrame: screen, gaps: 12, orientation: .horizontal
        )
        var state = ViewportState(selectedNodeId: first.id)
        func layout() -> [WindowToken: CGRect] {
            engine.resolvePrimaryContainerSpans(in: ws, workingFrame: screen, gaps: 12, orientation: .horizontal)
            engine.ensureSelectionVisible(node: first, context: context, state: &state)
            return engine.calculateLayout(
                state: state, workspaceId: ws, monitorFrame: screen,
                gaps: (horizontal: 12, vertical: 12), orientation: .horizontal
            )
        }
        let preferred = CGSize(width: 2560, height: 1440)
        XCTAssertEqual(layout()[tokens[0]]?.size, preferred)
        _ = engine.addWindow(token: tokens[1], to: ws, afterSelection: nil)
        let firstColumn = try XCTUnwrap(engine.findColumn(containing: first, in: ws))
        engine.applyPrimarySpanResize(2200, to: firstColumn, orientation: .horizontal)
        let pair = layout()
        XCTAssertEqual(pair[tokens[0]]?.size, CGSize(width: 2200, height: 1440))
        XCTAssertEqual(pair[tokens[1]]?.size, preferred)
    }

    func testResetNiriSizeRestoresBothAxesAndKeepsOtherColumnsPreferences() throws {
        let engine = makeNiri()
        let first = engine.addWindow(token: tokens[0], to: ws, afterSelection: nil)
        let second = engine.addWindow(token: tokens[1], to: ws, afterSelection: first.id)
        let firstColumn = try XCTUnwrap(engine.findColumn(containing: first, in: ws))
        let secondColumn = try XCTUnwrap(engine.findColumn(containing: second, in: ws))
        engine.applyPrimarySpanResize(2560, to: firstColumn, orientation: .horizontal)
        engine.applyPrimarySpanResize(2200, to: secondColumn, orientation: .horizontal)
        first.height = .fixed(1260)
        second.height = .fixed(1150)

        XCTAssertTrue(engine.resetWindowSize(first, in: ws, orientation: .horizontal))
        engine.resolvePrimaryContainerSpans(in: ws, workingFrame: screen, gaps: 12, orientation: .horizontal)
        let frames = engine.calculateLayout(
            state: ViewportState(selectedNodeId: first.id), workspaceId: ws, monitorFrame: screen,
            gaps: (horizontal: 12, vertical: 12), orientation: .horizontal
        )
        XCTAssertEqual(frames[tokens[0]]?.size, fullHD)
        XCTAssertEqual(frames[tokens[1]]?.size, CGSize(width: 2200, height: 1150))
        XCTAssertFalse(engine.resetWindowSize(first, in: ws, orientation: .horizontal))
    }

    func testNiriScrollsOnOverflowAndRecentersAfterRemoval() throws {
        let engine = makeNiri()
        let nodes = tokens.prefix(5).map { engine.addWindow(token: $0, to: ws, afterSelection: nil) }
        let context = NiriInteractionContext(
            workspaceId: ws, motion: .disabled, workingFrame: screen, gaps: 12, orientation: .horizontal
        )
        var state = ViewportState(selectedNodeId: nodes[0].id)
        func strip(_ index: Int) -> [LiveColumnMove.StripColumn] {
            engine.resolvePrimaryContainerSpans(in: ws, workingFrame: screen, gaps: 12, orientation: .horizontal)
            engine.ensureSelectionVisible(node: nodes[index], context: context, state: &state)
            return engine.liveColumnStrip(context: context, state: state)
        }
        let leading = strip(0)
        let trailing = strip(4)
        XCTAssertGreaterThan(try XCTUnwrap(leading.last).maxX, screen.maxX)
        XCTAssertLessThan(try XCTUnwrap(trailing.first).minX, screen.minX)
        XCTAssertLessThanOrEqual(try XCTUnwrap(trailing.last).maxX, screen.maxX)
        engine.removeWindow(token: tokens[4], in: ws)
        let four = strip(0)
        XCTAssertEqual(four[0].minX, screen.minX + 12, accuracy: 1)
        XCTAssertEqual(four[3].maxX, screen.maxX - 12, accuracy: 1)
        engine.removeWindow(token: tokens[3], in: ws)
        let three = strip(0)
        XCTAssertEqual(three[0].minX, strip(2)[0].minX, accuracy: 1)
        XCTAssertEqual(three[0].minX - screen.minX, screen.maxX - three[2].maxX, accuracy: 1)
    }

    func testNiriCentersColumnsIndependentlyAndPreservesManualWidth() throws {
        let engine = makeNiri()
        let first = engine.addWindow(token: tokens[0], to: ws, afterSelection: nil)
        var state = ViewportState(selectedNodeId: first.id)
        let context = NiriInteractionContext(
            workspaceId: ws, motion: .disabled, workingFrame: screen, gaps: 12, orientation: .horizontal
        )
        func layout() -> [WindowToken: CGRect] {
            engine.resolvePrimaryContainerSpans(in: ws, workingFrame: screen, gaps: 12, orientation: .horizontal)
            engine.ensureSelectionVisible(node: first, context: context, state: &state)
            return engine.calculateLayout(
                state: state, workspaceId: ws, monitorFrame: screen,
                gaps: (horizontal: 12, vertical: 12), orientation: .horizontal
            )
        }
        XCTAssertEqual(layout()[tokens[0]]?.size, fullHD)
        _ = engine.addWindow(token: tokens[1], to: ws, afterSelection: nil)
        let pair = layout()
        let editor = try XCTUnwrap(pair[tokens[0]])
        let browser = try XCTUnwrap(pair[tokens[1]])
        XCTAssertEqual(editor.size, fullHD)
        XCTAssertNil(engine.hitTestTiled(point: CGPoint(x: editor.midX, y: editor.maxY + 100), in: ws))
        XCTAssertEqual(editor.union(browser).midX, screen.midX, accuracy: 1)
        let third = engine.addWindow(token: tokens[2], to: ws, afterSelection: nil)
        let columns = engine.columns(in: ws)
        engine.moveWindowToColumn(third, from: columns[2], to: columns[1], in: ws)
        let stack = layout()
        XCTAssertEqual(stack[tokens[0]], editor)
        let top = try XCTUnwrap(stack[tokens[1]])
        let bottom = try XCTUnwrap(stack[tokens[2]])
        XCTAssertFalse(top.intersects(bottom))
        XCTAssertEqual(top.union(bottom).midY, screen.midY, accuracy: 1)
        engine.applyPrimarySpanResize(2560, to: columns[0], orientation: .horizontal)
        engine.removeWindow(token: tokens[2], in: ws)
        engine.removeWindow(token: tokens[1], in: ws)
        XCTAssertEqual(layout()[tokens[0]]?.size, CGSize(width: 2560, height: 1080))
        XCTAssertTrue(engine.interactiveResizeBegin(
            windowId: first.id, edges: .top, startLocation: .zero, in: ws, orientation: .horizontal
        ))
        XCTAssertTrue(engine.interactiveResizeUpdate(
            currentLocation: CGPoint(x: 0, y: 120), monitorFrame: screen,
            gaps: LayoutGaps(horizontal: 12, vertical: 12)
        ))
        engine.clearInteractiveResize()
        XCTAssertEqual(layout()[tokens[0]]?.size, CGSize(width: 2560, height: 1200))
        _ = engine.addWindow(token: tokens[1], to: ws, afterSelection: nil)
        let saved = engine.persistedPlacements(in: ws)
        let restored = makeNiri()
        XCTAssertTrue(restored.restoreInitialPlacements(saved, matching: Array(tokens.prefix(2)), in: ws))
        let node = try XCTUnwrap(restored.findNode(for: tokens[0], in: ws))
        var selection = ViewportState(selectedNodeId: node.id)
        restored.resolvePrimaryContainerSpans(in: ws, workingFrame: screen, gaps: 12, orientation: .horizontal)
        restored.ensureSelectionVisible(node: node, context: context, state: &selection)
        let frames = restored.calculateLayout(
            state: selection, workspaceId: ws, monitorFrame: screen,
            gaps: (horizontal: 12, vertical: 12), orientation: .horizontal
        )
        XCTAssertEqual(frames[tokens[0]]?.size, CGSize(width: 2560, height: 1200))
        XCTAssertEqual(frames[tokens[1]]?.size, fullHD)
    }
}
