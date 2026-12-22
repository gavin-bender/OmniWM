// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

@MainActor
final class WorkspaceBarIslandPanel {
    static let topBarCeiling = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
    static let islandLevel = NSWindow.Level(rawValue: topBarCeiling.rawValue + 1)
    static let overlayCeiling = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 2)

    private var configuredLevel: NSWindow.Level = .normal
    private var usesTopEdge = false
    var systemOverlay: WorkspaceBarSystemOverlay? {
        didSet {
            if systemOverlay != oldValue { updateLevel() }
        }
    }

    let panel: WorkspaceBarPanel
    let hostingView: NSHostingView<WorkspaceBarView>
    var slice: WorkspaceBarIslandSlice
    var lastAppliedFrame: NSRect?
    private var lastObservedFrame: NSRect?
    private var banners: [NativeNotificationBanner] = []

    init(
        panel: WorkspaceBarPanel,
        rootView: WorkspaceBarView,
        resolved: ResolvedBarSettings,
        monitor: Monitor,
        appearance: NSAppearance? = nil
    ) {
        let hostingView = WorkspaceBarHostingView(rootView: rootView)
        hostingView.registerForDraggedTypes([WorkspaceBarHostingView.widgetType])
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        panel.appearance = appearance
        hostingView.appearance = appearance
        self.panel = panel
        self.hostingView = hostingView
        slice = rootView.slice
        lastAppliedFrame = nil
        applySettings(resolved: resolved, monitor: monitor)
    }

    func applySettings(resolved: ResolvedBarSettings, monitor: Monitor) {
        let fillsMenuBar = resolved.notchMode == .fillLeftOfNotch
            || WorkspaceBarGeometry.nativeIslandGap(on: monitor, resolved: resolved) != nil
        panel.collectionBehavior = fillsMenuBar
            ? [.canJoinAllSpaces, .stationary]
            : [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let level = resolved.windowLevel.nsWindowLevel
        let position = WorkspaceBarGeometry.effectivePosition(for: monitor, resolved: resolved)
        usesTopEdge = fillsMenuBar || position.usesNotch
        if fillsMenuBar || (position == .overlappingMenuBar
            && (resolved.yieldToNativeMenuBar || (resolved.fullWidth && level.rawValue >= NSWindow.Level.mainMenu.rawValue))) {
            configuredLevel = Self.topBarCeiling
        } else if position.usesNotch {
            configuredLevel = NSWindow.Level(rawValue: min(level.rawValue, Self.topBarCeiling.rawValue))
        } else {
            configuredLevel = level
        }
        updateLevel()
    }

    func applyNotificationBanners(_ banners: [NativeNotificationBanner]) {
        self.banners = banners
        updateLevel()
    }

    private func updateLevel() {
        var level = configuredLevel.rawValue
        if usesTopEdge, let systemOverlay {
            level = min(level, Self.overlayCeiling.rawValue, systemOverlay.level - 1)
        }
        if !banners.isEmpty {
            let frame = ScreenCoordinateSpace.toWindowServer(rect: panel.frame)
            for banner in banners where frame.intersects(banner.affectedBand) {
                level = min(level, banner.level - 1)
            }
        }
        if panel.level.rawValue != level { panel.level = NSWindow.Level(rawValue: level) }
    }

    func applyFrame(
        _ frame: NSRect,
        fittingWidth: CGFloat = 0,
        using frameApplier: (WorkspaceBarPanel, NSRect) -> Void
    ) {
        let fitsOverflow = fittingWidth > frame.width
        if hostingView.rootView.fitsOverflow != fitsOverflow {
            hostingView.rootView.fitsOverflow = fitsOverflow
        }
        guard lastAppliedFrame != frame || lastObservedFrame != panel.frame else { return }
        frameApplier(panel, frame)
        panel.layoutIfNeeded()
        lastAppliedFrame = frame
        lastObservedFrame = panel.frame
        updateLevel()
    }

    func containsPointer(_ point: CGPoint) -> Bool {
        let frame = panel.frame
        return frame.contains(point)
            || (!frame.isEmpty && point.y == frame.maxY && (frame.minX ..< frame.maxX).contains(point.x))
    }
}
