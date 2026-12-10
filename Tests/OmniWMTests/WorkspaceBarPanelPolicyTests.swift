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
        island.overlayWindowNumber = 1
        XCTAssertLessThan(island.panel.level.rawValue, NSWindow.Level.statusBar.rawValue)
        island.applySettings(resolved: normal, monitor: monitor)
        XCTAssertLessThan(island.panel.level.rawValue, NSWindow.Level.statusBar.rawValue)
        island.overlayWindowNumber = nil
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

    func testNativeIslandPanelsCoverNativeMenusWhenSpotlightIsOpen() {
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
        island.overlayWindowNumber = 1
        XCTAssertEqual(island.panel.level, .statusBar)
        XCTAssertGreaterThan(island.panel.level.rawValue, Int(CGWindowLevelForKey(.mainMenuWindow)))
        XCTAssertTrue(island.panel.isOpaque)
        island.overlayWindowNumber = nil
        XCTAssertEqual(island.panel.level, WorkspaceBarIslandPanel.topBarCeiling)
    }

    func testNativeIslandBackdropCoversTheNativeMenuBackgroundAndPassesThroughClicks() {
        let panel = WorkspaceBarPanel.defaultPanel()
        let backdrop = WorkspaceBarNativeBackdrop(panel: panel)
        defer { backdrop.close() }

        XCTAssertGreaterThan(panel.level.rawValue, Int(CGWindowLevelForKey(.mainMenuWindow)))
        XCTAssertEqual(panel.level, .statusBar)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertTrue(panel.isOpaque)
    }

    func testTransparentNativeIslandBackdropBlendsIntoTheDesktopOnlyAtTheBottomEdge() throws {
        let screen = CGRect(x: 0, y: 0, width: 180, height: 120)
        let band = CGRect(x: 0, y: 66, width: 180, height: 54)
        let image = try XCTUnwrap(WorkspaceBarNativeBackdrop.render(
            wallpaper: nil, screen: screen, band: band, scale: 2, style: .transparent, opacity: 0.3, dark: false
        ))
        let data = try XCTUnwrap(image.dataProvider?.data) as Data
        XCTAssertEqual(image.alphaInfo, .premultipliedLast)
        func alpha(at row: Int) -> UInt8 { data[row * image.bytesPerRow + 3] }

        XCTAssertEqual(alpha(at: 0), 255)
        XCTAssertEqual(alpha(at: image.height - 15), 255)
        XCTAssertLessThan(alpha(at: image.height - 6), 255)
        XCTAssertGreaterThan(alpha(at: image.height - 6), 0)
        XCTAssertEqual(alpha(at: image.height - 1), 0)

        let panel = WorkspaceBarPanel.defaultPanel()
        let view = WorkspaceBarBackdropView(frame: band)
        panel.contentView = view
        panel.isOpaque = true
        view.update(image, region: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertFalse(panel.isOpaque)
        XCTAssertEqual(panel.backgroundColor, .clear)
        panel.close()
    }

    func testNativeIslandBackdropKeepsWallpaperAndUsesConfiguredColorAcrossTheRow() throws {
        let screen = CGRect(x: 110, y: -30, width: 90, height: 60)
        let band = CGRect(x: 110, y: 20, width: 90, height: 10)
        let context = try XCTUnwrap(CGContext(data: nil, width: 90, height: 60, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for (index, color) in [NSColor.red, .green, .blue].enumerated() {
            context.setFillColor(color.cgColor)
            context.fill(CGRect(x: index * 30, y: 48, width: 30, height: 12))
        }
        let wallpaper = try XCTUnwrap(context.makeImage())
        let transparent = try XCTUnwrap(WorkspaceBarNativeBackdrop.render(
            wallpaper: wallpaper, screen: screen, band: band, scale: 1, style: .transparent, opacity: 0, dark: false
        ))
        let original = NSBitmapImageRep(cgImage: transparent)
        for (x, channel) in [(15, \NSColor.redComponent), (45, \NSColor.greenComponent), (75, \NSColor.blueComponent)] {
            let pixel = try XCTUnwrap(original.colorAt(x: x, y: 5)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(pixel[keyPath: channel], 0.9)
        }

        let expected = NSColor(srgbRed: 0.16, green: 0.35, blue: 0.66, alpha: 1)
        var theme = ShellTheme.native
        theme.light[ShellRole.blue.rawValue] = expected
        let blue = try XCTUnwrap(ShellThemeColor("blue", theme: theme))
        let colored = try XCTUnwrap(WorkspaceBarNativeBackdrop.render(
            wallpaper: wallpaper, screen: screen, band: band, scale: 1, style: .palette(fill: blue, border: nil),
            opacity: 1, dark: false
        ))
        let data = try XCTUnwrap(colored.dataProvider?.data) as Data
        XCTAssertEqual(colored.colorSpace, CGColorSpace(name: CGColorSpace.sRGB))
        XCTAssertEqual(colored.alphaInfo, .noneSkipLast)
        for x in [15, 45, 75] {
            let offset = 5 * colored.bytesPerRow + x * 4
            XCTAssertEqual(CGFloat(data[offset]) / 255, expected.redComponent, accuracy: 0.01)
            XCTAssertEqual(CGFloat(data[offset + 1]) / 255, expected.greenComponent, accuracy: 0.01)
            XCTAssertEqual(CGFloat(data[offset + 2]) / 255, expected.blueComponent, accuracy: 0.01)
        }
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
