// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

final class WorkspaceBarFillLeftGeometryTests: XCTestCase {
    private func makeMonitor(
        frame: CGRect = CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleTop: CGFloat = 950,
        hasNotch: Bool = true,
        notchRange: ClosedRange<CGFloat>? = 656 ... 856,
        hasNativeDynamicIsland: Bool = false
    ) -> Monitor {
        Monitor(
            id: Monitor.ID(displayId: 1),
            displayId: 1,
            frame: frame,
            visibleFrame: CGRect(
                x: frame.minX,
                y: frame.minY,
                width: frame.width,
                height: visibleTop - frame.minY
            ),
            hasNotch: hasNotch,
            notchRange: notchRange,
            notchHeight: hasNativeDynamicIsland ? 47.5 : 0,
            name: "Test",
            hasNativeDynamicIsland: hasNativeDynamicIsland
        )
    }

    func testIslandUsesOneContinuousBackgroundAndKeepsWidgetsClearOfTheCapsule() throws {
        let monitor = makeMonitor(
            frame: CGRect(x: 200, y: 50, width: 1800, height: 1182),
            visibleTop: 1178,
            notchRange: 1065 ... 1135,
            hasNativeDynamicIsland: true
        )
        var resolved = makeResolved(notchMode: .off, height: 44, reserveLayoutSpace: true, yOffset: -20)
        resolved.fullWidth = true
        resolved.fullWidthNotchMode = .nativeDynamicIsland
        let geometry = WorkspaceBarGeometry.resolve(monitor: monitor, resolved: resolved, isVisible: true)
        let frame = geometry.frame(fittingLength: 0, monitor: monitor, resolved: resolved)
        XCTAssertEqual(frame, CGRect(x: 200, y: 1184, width: 1800, height: 48))
        let zones = try XCTUnwrap(geometry.zones(frame: frame, monitor: monitor, resolved: resolved))
        XCTAssertTrue(zones.fillsIslandBand)
        XCTAssertEqual(zones.notch, 793 ... 1007)
        XCTAssertEqual(zones.outerInset, 20)
        let spans = WorkspaceBarZoneLayout.spans(
            of: [.init(lane: .leading, length: 900), .init(lane: .trailing, length: 900)],
            length: frame.width, zones: zones, spacing: 8, inset: zones.outerInset
        )
        XCTAssertEqual(spans[0].start + spans[0].length, 785)
        XCTAssertEqual(spans[1].start, 1015)
        XCTAssertEqual(geometry.barHeight, 44)
        XCTAssertEqual(geometry.reservedInsets.top, 4)
        XCTAssertEqual(geometry.layoutVisibleFrame.maxY - geometry.reservedInsets.top, 1180)
        XCTAssertNil(WorkspaceBarGeometry.nativeIslandGap(on: makeMonitor(), resolved: resolved))
        resolved.position = .belowMenuBar
        XCTAssertNil(WorkspaceBarGeometry.nativeIslandGap(on: monitor, resolved: resolved))
    }

    func testCompactIslandOnlyChangesReservedSpaceAcrossNativeMenuReveals() throws {
        var resolved = makeResolved(notchMode: .off, height: 44, reserveLayoutSpace: true)
        resolved.fullWidth = true
        resolved.fullWidthNotchMode = .nativeDynamicIsland
        var frames: [CGRect] = []
        for inset: CGFloat in [0, 47.5, 54] {
            let monitor = makeMonitor(
                frame: CGRect(x: 0, y: 0, width: 1800, height: 1182),
                visibleTop: 1182 - inset, notchRange: 865 ... 935, hasNativeDynamicIsland: true
            )
            for compact in [false, true] {
                let bar = WorkspaceBarGeometry.resolve(
                    monitor: monitor, resolved: resolved, isVisible: true, compactMenuBar: compact
                )
                frames.append(bar.frame(fittingLength: 0, monitor: monitor, resolved: resolved))
                XCTAssertEqual(bar.barHeight, 44)
                XCTAssertEqual(bar.layoutVisibleFrame.maxY - bar.reservedInsets.top, compact ? 1134 : 1130)
                XCTAssertEqual(bar.layoutVisibleFrame.minY, monitor.visibleFrame.minY)
                let hidden = WorkspaceBarGeometry.resolve(
                    monitor: monitor, resolved: resolved, isVisible: false, compactMenuBar: compact
                )
                XCTAssertEqual(hidden.layoutVisibleFrame, monitor.visibleFrame)
                XCTAssertEqual(hidden.reservedInsets, .zero)
            }
        }
        XCTAssertTrue(frames.allSatisfy { $0 == frames.first })
        let external = makeMonitor(hasNotch: false, notchRange: nil)
        XCTAssertEqual(
            WorkspaceBarGeometry.resolve(monitor: external, resolved: resolved, isVisible: true),
            WorkspaceBarGeometry.resolve(monitor: external, resolved: resolved, isVisible: true, compactMenuBar: true)
        )
    }

    private func makeResolved(
        notchMode: WorkspaceBarNotchMode = .fillLeftOfNotch,
        position: WorkspaceBarPosition = .overlappingMenuBar,
        height: Double = 24,
        reserveLayoutSpace: Bool = false,
        xOffset: Double = 0,
        yOffset: Double = 0
    ) -> ResolvedBarSettings {
        ResolvedBarSettings(
            enabled: true,
            showLabels: true,
            showFloatingWindows: false,
            deduplicateAppIcons: false,
            hideEmptyWorkspaces: false,
            excludedBundleIDs: [],
            reserveLayoutSpace: reserveLayoutSpace,
            notchMode: notchMode,
            notchActiveZoneWidth: 180,
            systemStatsButton: false,
            position: position,
            windowLevel: .popup,
            height: height,
            backgroundOpacity: 0.1,
            inactiveIconOpacity: nil,
            transparentBackground: false,
            solidBlackBackground: false,
            showItemBackgrounds: true,
            showAccentHighlights: true,
            xOffset: xOffset,
            yOffset: yOffset,
            accentColor: nil,
            textColor: nil
        )
    }

    func testFillLeftOfNotchFrameUsesVirtualMidpointWithoutNotch() throws {
        let monitor = makeMonitor(hasNotch: false, notchRange: nil)
        let resolved = makeResolved(notchMode: .fillLeftOfNotch)
        let geometry = WorkspaceBarGeometry.resolve(monitor: monitor, resolved: resolved, isVisible: true)

        let frame = geometry.frame(fittingLength: 200, monitor: monitor, resolved: resolved)

        XCTAssertEqual(frame.minX, monitor.frame.minX)
        XCTAssertEqual(frame.maxX, monitor.frame.midX - WorkspaceBarGeometry.notchGap)
        XCTAssertEqual(frame.height, geometry.menuBarHeight)
        XCTAssertEqual(frame.minY, monitor.frame.maxY - geometry.menuBarHeight)
        XCTAssertEqual(geometry.effectivePosition, .overlappingMenuBar)
        XCTAssertEqual(geometry.barHeight, geometry.menuBarHeight)
        XCTAssertEqual(geometry.reservedInsets, .zero)
    }

    func testFillLeftOfNotchReservesItsOverlapWhenTheDisplayHasNoMenuBarStrip() throws {
        let monitor = makeMonitor(
            frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            visibleTop: 1440,
            hasNotch: false,
            notchRange: nil
        )
        let reserving = WorkspaceBarGeometry.resolve(
            monitor: monitor, resolved: makeResolved(reserveLayoutSpace: true), isVisible: true
        )
        let frame = reserving.frame(fittingLength: 200, monitor: monitor, resolved: makeResolved())

        XCTAssertEqual(reserving.reservedInsets.top, frame.height)
        XCTAssertEqual(reserving.reservedInsets.top, reserving.menuBarHeight)
        XCTAssertEqual(
            WorkspaceBarGeometry.resolve(monitor: monitor, resolved: makeResolved(), isVisible: true).reservedInsets,
            .zero
        )
        XCTAssertEqual(
            WorkspaceBarGeometry.resolve(
                monitor: monitor, resolved: makeResolved(reserveLayoutSpace: true), isVisible: false
            ).reservedInsets,
            .zero
        )
    }

    func testFillLeftOfNotchReservesNothingWhenTheMenuBarStripHoldsTheBar() throws {
        for hasNotch in [true, false] {
            let monitor = makeMonitor(hasNotch: hasNotch, notchRange: hasNotch ? 656 ... 856 : nil)
            let geometry = WorkspaceBarGeometry.resolve(
                monitor: monitor, resolved: makeResolved(reserveLayoutSpace: true), isVisible: true
            )

            XCTAssertEqual(geometry.reservedInsets, .zero)
        }
    }

    func testFillLeftOfNotchFrameWithTranslatedMonitor() throws {
        let monitor = makeMonitor(
            frame: CGRect(x: 100, y: 50, width: 1440, height: 900),
            visibleTop: 850,
            hasNotch: true,
            notchRange: 600 ... 840
        )
        let resolved = makeResolved(notchMode: .fillLeftOfNotch)
        let geometry = WorkspaceBarGeometry.resolve(monitor: monitor, resolved: resolved, isVisible: true)

        let frame = geometry.frame(fittingLength: 200, monitor: monitor, resolved: resolved)

        let expectedNotchStart = monitor.notchRange?.lowerBound ?? monitor.frame.midX
        let expectedMaxX = expectedNotchStart - WorkspaceBarGeometry.notchGap
        let expectedWidth = max(0, expectedMaxX - monitor.frame.minX)

        XCTAssertEqual(frame.minX, monitor.frame.minX)
        XCTAssertEqual(frame.maxX, expectedMaxX)
        XCTAssertEqual(frame.width, expectedWidth)
        XCTAssertEqual(frame.height, 100)
        XCTAssertEqual(frame.minY, monitor.frame.maxY - 100)
    }

    func testFillLeftOfNotchIgnoresCustomHeight() throws {
        let monitor = makeMonitor()
        let resolved = makeResolved(
            notchMode: .fillLeftOfNotch,
            position: .overlappingMenuBar,
            height: 30,
            reserveLayoutSpace: true,
            xOffset: 19,
            yOffset: -11
        )
        let geometry = WorkspaceBarGeometry.resolve(monitor: monitor, resolved: resolved, isVisible: true)

        let frame = geometry.frame(fittingLength: 200, monitor: monitor, resolved: resolved)

        let expectedNotchStart = monitor.notchRange?.lowerBound ?? monitor.frame.midX
        let expectedMaxX = expectedNotchStart - WorkspaceBarGeometry.notchGap
        let expectedWidth = max(0, expectedMaxX - monitor.frame.minX)

        XCTAssertEqual(frame.minX, monitor.frame.minX)
        XCTAssertEqual(frame.maxX, expectedMaxX)
        XCTAssertEqual(frame.width, expectedWidth)
        XCTAssertEqual(frame.height, 32)
        XCTAssertEqual(frame.minY, monitor.frame.maxY - 32)
        XCTAssertEqual(geometry.menuBarHeight, 32)
        XCTAssertEqual(geometry.barHeight, geometry.menuBarHeight)
        XCTAssertEqual(geometry.effectivePosition, .overlappingMenuBar)
        XCTAssertEqual(geometry.reservedInsets, .zero)
    }

    func testFillLeftOfNotchWithSplitModeIgnored() throws {
        let monitor = makeMonitor()
        let resolved = makeResolved(notchMode: .splitActiveLeft)
        let geometry = WorkspaceBarGeometry.resolve(monitor: monitor, resolved: resolved, isVisible: true)

        let frame = geometry.frame(fittingLength: 200, monitor: monitor, resolved: resolved)

        XCTAssertEqual(frame.width, 200)
        XCTAssertEqual(frame.minX, monitor.frame.midX - 100)
    }
}
