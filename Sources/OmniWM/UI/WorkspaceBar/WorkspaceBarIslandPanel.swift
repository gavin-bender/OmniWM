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
    private var sharesNativeIsland = false
    private var nativeBackdropView: WorkspaceBarBackdropView?
    var overlayWindowNumber: Int? {
        didSet {
            if overlayWindowNumber != oldValue { updateLevel() }
        }
    }

    private func updateLevel() {
        let overlayCeiling = sharesNativeIsland ? NSWindow.Level.statusBar : Self.overlayCeiling
        let level = overlayWindowNumber != nil && usesTopEdge
            ? NSWindow.Level(rawValue: min(configuredLevel.rawValue, overlayCeiling.rawValue))
            : configuredLevel
        if panel.level != level { panel.level = level }
        orderBelowOverlay()
    }

    func orderBelowOverlay() {
        guard sharesNativeIsland, panel.isVisible, let overlayWindowNumber else { return }
        // Spotlight and Siri use the status-bar level, which stays above the native menus.
        panel.order(.below, relativeTo: overlayWindowNumber)
    }

    let panel: WorkspaceBarPanel
    let hostingView: NSHostingView<WorkspaceBarView>
    var slice: WorkspaceBarIslandSlice
    var lastAppliedFrame: NSRect?
    private var lastObservedFrame: NSRect?

    init(panel: WorkspaceBarPanel, rootView: WorkspaceBarView, resolved: ResolvedBarSettings, monitor: Monitor) {
        let hostingView = WorkspaceBarHostingView(rootView: rootView)
        hostingView.registerForDraggedTypes([WorkspaceBarHostingView.widgetType])
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        let appearance = NSApplication.shared.appearance
        panel.appearance = appearance
        hostingView.appearance = appearance
        self.panel = panel
        self.hostingView = hostingView
        slice = rootView.slice
        lastAppliedFrame = nil
        applySettings(resolved: resolved, monitor: monitor)
    }

    func applySettings(resolved: ResolvedBarSettings, monitor: Monitor) {
        sharesNativeIsland = WorkspaceBarGeometry.nativeIslandGap(on: monitor, resolved: resolved) != nil
        let fillsMenuBar = resolved.notchMode == .fillLeftOfNotch || sharesNativeIsland
        updateNativeBackdropView()
        panel.collectionBehavior = fillsMenuBar
            ? [.canJoinAllSpaces, .stationary]
            : [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let level = resolved.windowLevel.nsWindowLevel
        let position = WorkspaceBarGeometry.effectivePosition(for: monitor, resolved: resolved)
        usesTopEdge = fillsMenuBar || position.usesNotch
        if fillsMenuBar || (position == .overlappingMenuBar && (resolved.fullWidth || resolved.yieldToNativeMenuBar)) {
            configuredLevel = Self.topBarCeiling
        } else if position.usesNotch {
            configuredLevel = NSWindow.Level(rawValue: min(level.rawValue, Self.topBarCeiling.rawValue))
        } else {
            configuredLevel = level
        }
        updateLevel()
    }

    private func updateNativeBackdropView() {
        if sharesNativeIsland, nativeBackdropView == nil {
            let view = WorkspaceBarBackdropView(frame: hostingView.frame)
            panel.contentView = view
            hostingView.frame = view.bounds
            hostingView.autoresizingMask = [.width, .height]
            view.addSubview(hostingView)
            nativeBackdropView = view
            panel.backgroundColor = .windowBackgroundColor
            panel.isOpaque = true
        } else if !sharesNativeIsland, nativeBackdropView != nil {
            hostingView.removeFromSuperview()
            panel.contentView = hostingView
            nativeBackdropView = nil
            panel.backgroundColor = .clear
            panel.isOpaque = false
        }
    }

    func setNativeBackdrop(_ image: CGImage?, region: CGRect) {
        nativeBackdropView?.update(image, region: region)
    }

    func applyFrame(
        _ frame: NSRect,
        using frameApplier: (WorkspaceBarPanel, NSRect) -> Void
    ) {
        guard lastAppliedFrame != frame || lastObservedFrame != panel.frame else { return }
        frameApplier(panel, frame)
        panel.layoutIfNeeded()
        lastAppliedFrame = frame
        lastObservedFrame = panel.frame
    }

    func containsPointer(_ point: CGPoint) -> Bool {
        let frame = panel.frame
        return frame.contains(point)
            || (!frame.isEmpty && point.y == frame.maxY && (frame.minX ..< frame.maxX).contains(point.x))
    }
}
