// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import OmniWMIPC
import SwiftUI
import XCTest

@MainActor
final class WorkspaceBarShellTargetTests: XCTestCase {
    func testShellTargetsResolveToNativeHitTargets() {
        let workspaceId = WorkspaceDescriptor.ID()
        let token = WindowToken(pid: 41, windowId: 7)
        let window = WorkspaceBarWindowItem(
            id: token,
            handle: WindowHandle(id: token),
            windowId: 7,
            appName: "Mail",
            bundleId: nil,
            icon: nil,
            isFocused: false,
            windowCount: 1,
            hiddenWindowCount: 0,
            allWindows: []
        )
        let snapshot = WorkspaceBarSnapshot(
            projection: WorkspaceBarProjection(
                items: [WorkspaceBarItem(
                    id: workspaceId,
                    name: "1",
                    rawName: "1",
                    isFocused: true,
                    tiledWindows: [window],
                    floatingWindows: []
                )],
                scratchpads: []
            ),
            backgroundOpacity: 0.6,
            barHeight: 24
        )
        let resolve = { (text: String) in
            WorkspaceBarManager.shellTarget(
                text,
                sessionToken: "session",
                snapshot: snapshot,
                workspaceId: { $0 == "1" ? workspaceId : nil }
            )
        }
        let id = IPCWindowOpaqueID.encode(pid: 41, windowId: 7, sessionToken: "session")
        let stale = IPCWindowOpaqueID.encode(pid: 41, windowId: 7, sessionToken: "other")

        XCTAssertEqual(resolve("workspace 1"), .workspace(workspaceId))
        XCTAssertEqual(resolve("scratchpad 2"), .scratchpad(2))
        XCTAssertEqual(resolve("window \(id)"), .window(workspaceId, token))
        XCTAssertNil(resolve("window \(stale)"))
        XCTAssertNil(resolve("workspace 9"))
        XCTAssertNil(resolve("everything"))
    }

    func testBarStyleClicksMapToNativeBarActions() throws {
        let id = IPCWindowOpaqueID.encode(pid: 41, windowId: 7, sessionToken: "session")
        let click = { (text: String) in
            ShellRequest(text).flatMap { WorkspaceBarManager.barClick(for: $0, sessionToken: "session") }
        }
        XCTAssertEqual(click("window focus \(id)"), .focusWindow(WindowToken(pid: 41, windowId: 7)))
        XCTAssertEqual(click("switch-workspace 3"), .focusWorkspace(rawName: "3"))
        XCTAssertEqual(click("scratchpad toggle 2"), try .toggleScratchpad(XCTUnwrap(ScratchpadIndex(2))))
        XCTAssertNil(click("window close \(id)"))
        XCTAssertNil(click("switch-workspace next"))
        XCTAssertNil(click("window focus \(IPCWindowOpaqueID.encode(pid: 41, windowId: 7, sessionToken: "other"))"))
    }

    func testAPaletteFillPaintsTheBarAndItsBorder() throws {
        let fill = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        let border = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        var theme = ShellTheme.native
        for (role, color) in [(ShellRole.surface, fill), (.border, border)] {
            theme.light[role.rawValue] = color
            theme.dark[role.rawValue] = color
        }
        let painted = try renderedBar(
            fill: ShellThemeColor("surface", theme: theme),
            border: ShellThemeColor("border", theme: theme)
        )
        XCTAssertGreaterThan(painted.center.redComponent - painted.center.blueComponent, 0.7)
        XCTAssertGreaterThan(painted.edge.blueComponent - painted.edge.redComponent, 0.7)

        let plain = try renderedBar(
            fill: ShellThemeColor("surface", theme: theme),
            border: ShellThemeColor("border", theme: theme),
            transparent: true
        )
        XCTAssertEqual(plain.center.alphaComponent, 0)
        XCTAssertEqual(plain.edge.alphaComponent, 0)

        let faded = try renderedBar(
            fill: ShellThemeColor("surface/0.5", theme: theme),
            border: nil,
            opacity: 0.4
        )
        XCTAssertEqual(faded.center.alphaComponent, 0.2)
        XCTAssertGreaterThan(faded.center.redComponent - faded.center.blueComponent, 0.7)

        let black = try renderedBar(
            fill: ShellThemeColor("surface", theme: theme),
            border: ShellThemeColor("border", theme: theme),
            opacity: 0,
            transparent: true,
            solidBlack: true
        )
        for color in [black.center, black.edge] {
            XCTAssertEqual(color.redComponent, 0)
            XCTAssertEqual(color.greenComponent, 0)
            XCTAssertEqual(color.blueComponent, 0)
            XCTAssertEqual(color.alphaComponent, 1)
        }
    }

    func testTransparentDesktopThemeGradientCrossesEmptySlotsAndFollowsOpacity() throws {
        let config = ShellConfig().previewPalette(named: "everforest")
        XCTAssertEqual(config.themeName, "everforest")
        for appearance in [ShellPalette.lightAppearance, ShellPalette.darkAppearance] {
            let palette = ShellPalette(theme: config.theme, appearance: appearance, forTransparentBar: true)
            let contrast = try XCTUnwrap(palette.barContrast)
            for opacity in [0.0, 1.0] {
                let painted = try renderedBar(
                    fill: nil, border: nil, opacity: opacity, transparent: true, barContrast: contrast,
                    widgets: [WorkspaceBarShellWidget(id: "clock", size: CGSize(width: 32, height: 20), lane: .center)]
                )
                XCTAssertEqual(painted.center.alphaComponent, painted.edge.alphaComponent, accuracy: 0.01)
                if opacity == 0 {
                    XCTAssertEqual(painted.center.alphaComponent, 0)
                    XCTAssertEqual(painted.low.alphaComponent, 0)
                    XCTAssertEqual(painted.high.alphaComponent, 0)
                } else {
                    XCTAssertGreaterThan(painted.center.alphaComponent, 0)
                    XCTAssertGreaterThan(abs(painted.high.alphaComponent - painted.low.alphaComponent), 0.05)
                }
            }
        }
    }

    func testTransparentTopBarFadesFromScreenEdgeToDesktop() throws {
        for contrast: ShellBarContrast? in [nil, .dark] {
            let painted = try renderedBar(
                fill: nil, border: nil, opacity: 0.6, transparent: true,
                barContrast: contrast, position: .overlappingMenuBar
            )
            // Bitmap row zero is the top of the captured view.
            XCTAssertEqual(painted.low.alphaComponent, 0.6, accuracy: 0.06)
            XCTAssertEqual(painted.center.alphaComponent, 0.3, accuracy: 0.04)
            XCTAssertEqual(painted.high.alphaComponent, 0, accuracy: 0.06)
        }
        let bottom = try renderedBar(fill: nil, border: nil, transparent: true)
        XCTAssertEqual(bottom.center.alphaComponent, 0)
    }

    func testIslandGradientCoversTheFullBandAndContinuesBehindTheCapsule() throws {
        let painted = try renderedBar(
            fill: nil, border: nil, opacity: 0.6, transparent: true,
            position: .overlappingMenuBar, islandBand: true
        )
        XCTAssertEqual(painted.low.alphaComponent, 0.6, accuracy: 0.04)
        XCTAssertEqual(painted.center.alphaComponent, 0.3, accuracy: 0.03)
        XCTAssertEqual(painted.edge.alphaComponent, painted.center.alphaComponent, accuracy: 0.01)
        XCTAssertEqual(painted.high.alphaComponent, 0, accuracy: 0.04)
    }

    private func renderedBar(
        fill: ShellThemeColor?,
        border: ShellThemeColor?,
        opacity: Double = 1,
        transparent: Bool = false,
        solidBlack: Bool = false,
        barContrast: ShellBarContrast? = nil,
        position: WorkspaceBarPosition = .bottom,
        islandBand: Bool = false,
        widgets: [WorkspaceBarShellWidget] = []
    ) throws -> (center: NSColor, edge: NSColor, low: NSColor, high: NSColor) {
        var snapshot = WorkspaceBarSnapshot(
            projection: WorkspaceBarProjection(items: [], scratchpads: []),
            backgroundOpacity: opacity,
            transparentBackground: transparent,
            solidBlackBackground: solidBlack,
            barHeight: islandBand ? 44 : 24,
            barFill: fill,
            barBorder: border
        )
        snapshot.barContrast = barContrast
        let model = WorkspaceBarModel(snapshot: snapshot.replacingShellWidgets(widgets))
        model.position = position
        model.zones = islandBand
            ? WorkspaceBarZones(notch: 793 ... 1007, mode: .nativeDynamicIsland, fillsIslandBand: true)
            : WorkspaceBarZones(notch: nil, mode: .rightOfNotch)
        let frame = CGRect(x: 0, y: 0, width: islandBand ? 1800 : 80, height: islandBand ? 48 : 24)
        let hosting = NSHostingView(
            rootView: WorkspaceBarView(
                model: model,
                motionPolicy: MotionPolicy(animationsEnabled: false)
            )
            .frame(width: frame.width, height: frame.height)
        )
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        let pixel = { (x: Int, y: Int) in
            try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        }
        let x = bitmap.pixelsWide / 2
        let y = bitmap.pixelsHigh / 2
        let colors = try (
            center: pixel(x, y),
            edge: pixel(0, y),
            low: pixel(x, 1),
            high: pixel(x, bitmap.pixelsHigh - 2)
        )
        withExtendedLifetime(window) {}
        return colors
    }
}
