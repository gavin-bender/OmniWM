// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class WorkspaceBarPanelPolicyTests: XCTestCase {
    private let monitor = Monitor(
        id: .init(displayId: 7),
        displayId: 7,
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950),
        hasNotch: false,
        name: "Plain"
    )

    func testExistingPanelRestoresConfiguredPolicyWhenLeavingFillMode() {
        let normal = makeResolved(notchMode: .off, windowLevel: .screensaver)
        let island = makeIsland(resolved: normal)
        defer { island.panel.close() }
        XCTAssertEqual(island.panel.level.rawValue, NSWindow.Level.statusBar.rawValue + 2)
        island.systemOverlay = .init(level: NSWindow.Level.statusBar.rawValue, replacesIsland: false)
        XCTAssertLessThan(island.panel.level.rawValue, NSWindow.Level.statusBar.rawValue)
        island.applySettings(resolved: normal, monitor: monitor)
        XCTAssertLessThan(island.panel.level.rawValue, NSWindow.Level.statusBar.rawValue)
        island.systemOverlay = nil
        XCTAssertGreaterThan(island.panel.level.rawValue, NSWindow.Level.statusBar.rawValue)
        XCTAssertEqual(island.panel.collectionBehavior, [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary])

        island.applySettings(
            resolved: makeResolved(notchMode: .fillLeftOfNotch, windowLevel: .screensaver),
            monitor: monitor
        )
        XCTAssertEqual(island.panel.level.rawValue, NSWindow.Level.statusBar.rawValue + 2)
        XCTAssertEqual(island.panel.collectionBehavior, [.canJoinAllSpaces, .stationary])

        island.applySettings(resolved: makeResolved(notchMode: .off, windowLevel: .floating), monitor: monitor)
        XCTAssertEqual(island.panel.level, .floating)
        XCTAssertEqual(island.panel.collectionBehavior, [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary])
    }

    func testIslandPanelsYieldToSpotlightWithoutAnOpaqueMask() {
        let display = Monitor(
            id: monitor.id, displayId: monitor.displayId, frame: monitor.frame, visibleFrame: monitor.visibleFrame,
            hasNotch: true, notchRange: 720 ... 792, name: "Native Island", hasNativeDynamicIsland: true
        )
        var resolved = makeResolved(notchMode: .off, windowLevel: .popup)
        resolved.fullWidth = true
        resolved.fullWidthNotchMode = .nativeDynamicIsland
        let island = makeIsland(resolved: resolved)
        defer { island.panel.close() }
        island.applySettings(resolved: resolved, monitor: display)
        island.systemOverlay = .init(level: NSWindow.Level.statusBar.rawValue, replacesIsland: false)
        XCTAssertEqual(island.panel.level, WorkspaceBarIslandPanel.overlayCeiling)
        XCTAssertFalse(island.panel.isOpaque)
        island.systemOverlay = nil
        XCTAssertEqual(island.panel.level, WorkspaceBarIslandPanel.topBarCeiling)
    }

    func testNativeHUDDetectionIgnoresTheMenuBarAndTargetsOnlyItsDisplay() {
        let display = Monitor(
            id: monitor.id, displayId: monitor.displayId, frame: monitor.frame, visibleFrame: monitor.visibleFrame,
            hasNotch: true, notchRange: 680 ... 832, notchHeight: 36, name: "Native Island", hasNativeDynamicIsland: true
        )
        let other = Monitor(
            id: .init(displayId: 8), displayId: 8, frame: monitor.frame.offsetBy(dx: -1512, dy: 0),
            visibleFrame: monitor.visibleFrame.offsetBy(dx: -1512, dy: 0), hasNotch: false, name: "External"
        )
        let status = NSWindow.Level.statusBar.rawValue
        let hudLevel = status - 3
        let hud = CGRect(x: 825, y: 928, width: 110, height: 48)
        let menu = CGRect(x: 0, y: 946, width: 1512, height: 36)
        let statusItem = CGRect(x: 1390, y: 946, width: 32, height: 36)
        let spotlight = CGRect(x: -1080, y: 650, width: 620, height: 60)
        let idleWindows = [window(menu, level: status, owner: 1), window(statusItem, level: status, owner: 1),
                           window(hud, level: hudLevel, owner: 1, alpha: 0)]
        let bundles = [pid_t(1): "com.apple.MenuBarAgent", pid_t(2): "com.apple.Spotlight"]
        XCTAssertTrue(WorkspaceBarSystemOverlay.detect(in: idleWindows, on: [display, other]) { bundles[$0] }.isEmpty)
        let windows = idleWindows + [window(hud, level: hudLevel, owner: 1), window(spotlight, level: status, owner: 2)]
        let overlays = WorkspaceBarSystemOverlay.detect(in: windows, on: [display, other]) { bundles[$0] }
        XCTAssertEqual(overlays, [
            display.id: .init(level: hudLevel, replacesIsland: true),
            other.id: .init(level: status, replacesIsland: false)
        ])
        let island = makeIsland(resolved: makeResolved(notchMode: .off, windowLevel: .screensaver))
        defer { island.panel.close() }
        island.systemOverlay = overlays[display.id]
        XCTAssertEqual(island.panel.level.rawValue, hudLevel - 1)
        island.systemOverlay = nil
        XCTAssertEqual(island.panel.level, WorkspaceBarIslandPanel.topBarCeiling)
    }

    private func window(_ frame: CGRect, level: Int, owner: pid_t, alpha: Double = 1) -> [String: Any] {
        [
            kCGWindowBounds as String: ScreenCoordinateSpace.toWindowServer(rect: frame).dictionaryRepresentation,
            kCGWindowLayer as String: level,
            kCGWindowOwnerPID as String: owner,
            kCGWindowAlpha as String: alpha
        ]
    }

    private func makeIsland(resolved: ResolvedBarSettings) -> WorkspaceBarIslandPanel {
        let snapshot = WorkspaceBarSnapshot(
            projection: WorkspaceBarProjection(items: [], scratchpads: []),
            backgroundOpacity: 0.6,
            barHeight: 24
        )
        return WorkspaceBarIslandPanel(
            panel: WorkspaceBarPanel.defaultPanel(),
            rootView: WorkspaceBarView(
                model: WorkspaceBarModel(snapshot: snapshot),
                motionPolicy: MotionPolicy(animationsEnabled: false)
            ),
            resolved: resolved,
            monitor: monitor
        )
    }

    private func makeResolved(
        notchMode: WorkspaceBarNotchMode,
        windowLevel: WorkspaceBarWindowLevel
    ) -> ResolvedBarSettings {
        ResolvedBarSettings(
            enabled: true,
            showLabels: true,
            showFloatingWindows: false,
            deduplicateAppIcons: false,
            hideEmptyWorkspaces: false,
            excludedBundleIDs: [],
            reserveLayoutSpace: false,
            notchMode: notchMode,
            notchActiveZoneWidth: 180,
            systemStatsButton: false,
            position: .overlappingMenuBar,
            windowLevel: windowLevel,
            height: 24,
            backgroundOpacity: 0.6,
            inactiveIconOpacity: nil,
            transparentBackground: false,
            solidBlackBackground: false,
            showItemBackgrounds: true,
            showAccentHighlights: true,
            xOffset: 0,
            yOffset: 0,
            accentColor: nil,
            textColor: nil
        )
    }
}
