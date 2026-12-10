// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

@MainActor
final class WorkspaceBarInstance {
    let monitorId: Monitor.ID
    private let measurementView: NSHostingView<WorkspaceBarMeasurementView>
    let model: WorkspaceBarModel

    var primary: WorkspaceBarIslandPanel
    var secondary: WorkspaceBarIslandPanel?
    var nativeBackdrop: WorkspaceBarNativeBackdrop?
    var monitor: Monitor
    private var measuredLengths: [WorkspaceBarIslandSlice: CGFloat] = [:]
    private var fullscreenBackgroundCollapse: Task<Void, Never>?
    private var retractionTask: Task<Void, Never>?
    var screenDisplayId: CGDirectDisplayID?

    init(
        monitor: Monitor,
        primary: WorkspaceBarIslandPanel,
        measurementView: NSHostingView<WorkspaceBarMeasurementView>,
        model: WorkspaceBarModel,
        screenDisplayId: CGDirectDisplayID?
    ) {
        monitorId = monitor.id
        self.monitor = monitor
        self.primary = primary
        self.measurementView = measurementView
        self.model = model
        self.screenDisplayId = screenDisplayId
    }

    static func splits(
        _ snapshot: WorkspaceBarSnapshot,
        geometry: WorkspaceBarGeometry,
        monitor: Monitor,
        resolved: ResolvedBarSettings
    ) -> Bool {
        if WorkspaceBarGeometry.nativeIslandGap(on: monitor, resolved: resolved) != nil { return true }
        return resolved.notchMode.isSplit
            && snapshot.items.contains(where: \.isFocused)
            && geometry.splitAvailableWidths(monitor: monitor, resolved: resolved) != nil
    }

    static func scratchpadWidth(
        on slice: WorkspaceBarIslandSlice,
        geometry: WorkspaceBarGeometry,
        monitor: Monitor,
        resolved: ResolvedBarSettings
    ) -> CGFloat {
        if let split = geometry.nativeIslandSplit(on: monitor, resolved: resolved) {
            return slice == .secondary ? (split.secondaryFrame?.width ?? 0) : split.activeFrame.width
        }
        return if slice == .secondary {
            geometry.splitAvailableWidths(monitor: monitor, resolved: resolved)?.secondary ?? monitor.frame.width
        } else if resolved.notchMode == .fillLeftOfNotch {
            geometry.frame(fittingLength: 0, monitor: monitor, resolved: resolved).width
        } else {
            geometry.availableWidth(monitor: monitor, resolved: resolved)
        }
    }

    func splitLayout(
        geometry: WorkspaceBarGeometry,
        snapshot: WorkspaceBarSnapshot,
        monitor: Monitor,
        resolved: ResolvedBarSettings
    ) -> WorkspaceBarSplitLayout? {
        if let split = geometry.nativeIslandSplit(on: monitor, resolved: resolved) { return split }
        guard Self.splits(snapshot, geometry: geometry, monitor: monitor, resolved: resolved) else {
            return nil
        }
        return geometry.splitFrame(
            activeWidth: measuredLength(for: snapshot, slice: .active),
            secondaryWidth: snapshot.shellWidgets.contains { $0.island == .secondary }
                ? measuredLength(for: snapshot, slice: .secondary)
                : nil,
            monitor: monitor,
            resolved: resolved
        )
    }

    func measuredLength(for snapshot: WorkspaceBarSnapshot, slice: WorkspaceBarIslandSlice) -> CGFloat {
        if let cached = measuredLengths[slice] {
            return cached
        }
        measurementView.rootView = WorkspaceBarMeasurementView(snapshot: snapshot, slice: slice)
        measurementView.layoutSubtreeIfNeeded()
        let length = snapshot.orientation.isVertical
            ? measurementView.fittingSize.height
            : measurementView.fittingSize.width
        measuredLengths[slice] = length
        return length
    }

    func applyCurrentAppearance() {
        let appearance = NSApplication.shared.appearance
        primary.panel.appearance = appearance
        primary.hostingView.appearance = appearance
        secondary?.panel.appearance = appearance
        secondary?.hostingView.appearance = appearance
        measurementView.appearance = appearance
    }

    func updateSnapshot(_ snapshot: WorkspaceBarSnapshot) {
        guard model.snapshot != snapshot else { return }
        model.snapshot = snapshot
        measuredLengths = [:]
    }

    func updateFullscreenBackgroundExtension(fadeDuration: Double, onCollapse: @escaping @MainActor () -> Void) {
        let target = model.snapshot.fullscreenBackgroundExtension
        if target > 0 || fadeDuration == 0 {
            fullscreenBackgroundCollapse?.cancel()
            fullscreenBackgroundCollapse = nil
            model.displayedFullscreenBackgroundExtension = target
        } else if model.displayedFullscreenBackgroundExtension > 0, fullscreenBackgroundCollapse == nil {
            fullscreenBackgroundCollapse = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(fadeDuration)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                fullscreenBackgroundCollapse = nil
                model.displayedFullscreenBackgroundExtension = 0
                onCollapse()
            }
        }
    }

    func applyVisibility(_ visible: Bool, retract: Bool = false, duration: TimeInterval = 0) {
        let wasRetracted = model.isRetracted
        model.isRetracted = retract
        let panels = [primary.panel, secondary?.panel].compactMap { $0 }
        for panel in panels where panel.ignoresMouseEvents == visible {
            panel.ignoresMouseEvents = !visible
        }
        if retract, duration > 0 {
            if !wasRetracted, primary.panel.isVisible {
                retractionTask = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(duration)) } catch { return }
                    guard let self else { return }
                    retractionTask = nil
                    for panel in panels { panel.orderOut(nil) }
                    self.nativeBackdrop?.setVisible(false)
                }
            }
            return
        }

        retractionTask?.cancel()
        retractionTask = nil
        for panel in panels where panel.isVisible != visible {
            if visible { panel.orderFrontRegardless() } else { panel.orderOut(nil) }
        }
        nativeBackdrop?.setVisible(visible)
        if visible {
            primary.orderBelowOverlay()
            secondary?.orderBelowOverlay()
        }
    }

    func updateMonitor(_ monitor: Monitor, screen: NSScreen?) -> Bool {
        let nextScreenDisplayId = screen?.displayId

        if let currentScreenDisplayId = screenDisplayId,
           nextScreenDisplayId != currentScreenDisplayId
        {
            return false
        }

        if nextScreenDisplayId == nil, screenDisplayId != nil {
            return false
        }

        self.monitor = monitor
        screenDisplayId = nextScreenDisplayId
        primary.panel.targetScreen = screen
        secondary?.panel.targetScreen = screen

        return true
    }

    func applyPanelSettings(resolved: ResolvedBarSettings) {
        primary.applySettings(resolved: resolved, monitor: monitor)
        secondary?.applySettings(resolved: resolved, monitor: monitor)
    }

    func surfaceId() -> String {
        "workspace-bar-\(String(describing: monitorId))"
    }

    func secondarySurfaceId() -> String {
        "workspace-bar-secondary-\(String(describing: monitorId))"
    }

    static let surfacePolicy = SurfacePolicy(
        kind: .workspaceBar,
        hitTestPolicy: .interactive,
        capturePolicy: .included,
        suppressesManagedFocusRecovery: false
    )
}
