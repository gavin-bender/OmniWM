// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension WorkspaceBarManager {
    var needsAutoHideMouseMoves: Bool {
        !autoHideState.targets.isEmpty
    }

    var needsFullscreenItemHoverMouseMoves: Bool {
        barsByMonitor.values.contains { $0.model.snapshot.hideItemsUntilHovered }
    }

    func isPointerRevealed(on monitorId: Monitor.ID) -> Bool {
        autoHideState.revealed.contains(monitorId)
    }

    func hasOpenBarWidget(on monitorId: Monitor.ID) -> Bool {
        if BundledBeacon.shared.activities.current?.expandedDisplay == monitorId.displayId { return true }
        guard let key = shellHost?.popout?.key else { return false }
        return key.placement == .bar && key.monitor == monitorId
    }

    func updateOpenWidgetBar() {
        for instance in barsByMonitor.values {
            instance.model.hasOpenWidget = hasOpenBarWidget(on: instance.monitorId)
        }
        refreshAutoHide()
        controller?.requestWorkspaceBarRefresh()
    }

    func handleAutoHideMouseMoved(at pointer: CGPoint) {
        let pointer = controller?.pointerEdgeBarrier.workspaceBarPointer(pointer) ?? pointer
        handleShellEdgeHover(at: pointer)
        updateFullscreenItemHover(at: pointer)
        guard needsAutoHideMouseMoves || !autoHideState.revealed.isEmpty || !autoHideDelays.pendingIds.isEmpty
        else { return }
        let desired = autoHideState.desired(pointer: pointer)
        var changed = false
        for id in desired.union(autoHideState.revealed).union(autoHideDelays.pendingIds) {
            let reveals = desired.contains(id)
            guard reveals != autoHideState.revealed.contains(id) else {
                autoHideDelays.cancel(id)
                continue
            }
            let delay = autoHideDelayMilliseconds(revealing: reveals, for: id)
            guard delay <= 0 else {
                autoHideDelays.schedule(revealing: reveals, for: id, afterMilliseconds: delay) { [weak self] in
                    self?.completeAutoHideDelay(for: id)
                }
                continue
            }
            autoHideDelays.cancel(id)
            autoHideState.setRevealed(reveals, for: id)
            changed = true
        }
        if changed {
            controller?.requestWorkspaceBarRefresh()
        }
    }

    func updateFullscreenItemHover(at pointer: CGPoint) {
        for instance in barsByMonitor.values where instance.model.snapshot.hideItemsUntilHovered {
            let id = instance.monitorId
            if let bar = lastBars.first(where: { $0.monitor.id == id }),
               bar.revealsAtTopEdge || revealedMenuMonitors.contains(id)
            {
                applyVisibility(bar.visible, on: id, pointer: pointer)
            }
            let hovered = Set<WorkspaceBarIslandSlice>([instance.primary, instance.secondary].compactMap { island in
                guard let island, island.panel.isVisible, !instance.model.isRetracted,
                      island.containsPointer(pointer) else { return nil }
                return island.slice
            })
            if instance.model.hoveredSlices != hovered { instance.model.hoveredSlices = hovered }
        }
    }

    private func autoHideDelayMilliseconds(revealing: Bool, for id: Monitor.ID) -> Double {
        guard let settings = controller?.settings.workspaceBar,
              let isVisible = autoHideState.isVisible(on: id)
        else { return 0 }
        guard revealing else { return settings.resolvedAutoHideHideDelayMilliseconds }
        return isVisible ? 0 : settings.resolvedAutoHideRevealDelayMilliseconds
    }

    private func completeAutoHideDelay(for id: Monitor.ID) {
        guard let controller else { return }
        let pointer = controller.pointerEdgeBarrier.workspaceBarPointer(controller.currentMouseLocation())
        let reveals = autoHideState.desired(pointer: pointer)
            .contains(id)
        guard reveals != autoHideState.revealed.contains(id) else { return }
        autoHideState.setRevealed(reveals, for: id)
        controller.requestWorkspaceBarRefresh()
    }

    func refreshAutoHide() {
        guard let controller else { return }
        guard needsAutoHideMouseMoves else {
            updateFullscreenItemHover(at: controller.currentMouseLocation())
            return
        }
        let popupFrames = controller.ownedWindowRegistry.visibleSurfaceInfos().filter {
            [.hiddenBarPanel, .statusPanel].contains($0.kind)
        }.compactMap(\.frame)
        for index in autoHideState.targets.indices {
            guard let instance = barsByMonitor[autoHideState.targets[index].id] else { continue }
            let isPinned = dragController.isDragging
                || menuMonitorId == instance.monitorId
                || (renamePanel?.isVisible == true && renameMonitorId == instance.monitorId)
                || hoverPreview?.visibleTarget.map { instance.monitor.frame.contains($0.attachment.anchor) } == true
                || popupFrames.contains { instance.monitor.frame.contains($0.center) }
                || hasOpenBarWidget(on: instance.monitorId)
            autoHideState.setPresentation(at: index, isVisible: instance.primary.panel.isVisible, isPinned: isPinned)
        }
        handleAutoHideMouseMoved(at: controller.currentMouseLocation())
    }

    func rebuildAutoHideTargets() {
        guard let controller else { return }
        let hadTargets = !autoHideState.targets.isEmpty
        let targets = barsByMonitor.values.compactMap { instance -> WorkspaceBarAutoHideTarget? in
            let resolved = controller.settings.workspaceBar.resolved(for: instance.monitor)
            guard resolved.edgeReveal, controller.canAutoHideWorkspaceBar(on: instance.monitor, resolved: resolved)
            else { return nil }
            let panels = [instance.primary.panel, instance.secondary?.panel].compactMap { $0 }
            return WorkspaceBarAutoHideTarget(
                monitor: instance.monitor,
                frames: panels.map(\.frame),
                resolved: resolved
            )
        }
        autoHideState.replaceTargets(targets)
        if hadTargets || !targets.isEmpty {
            controller.pointerEdgeBarrier.publishBarRevealTargets(targets)
        }
        controller.mouseEventHandler.reconcileMouseMoveSubscription()
        if needsAutoHideMouseMoves {
            refreshAutoHide()
        } else {
            handleAutoHideMouseMoved(at: controller.currentMouseLocation())
        }
    }

    func applyVisibility(_ visible: Bool, on monitorId: Monitor.ID, pointer: CGPoint? = nil) {
        guard let instance = barsByMonitor[monitorId] else { return }
        defer {
            let primary = instance.primary.panel
            let secondary = instance.secondary?.panel
            shownBarFrames[monitorId] = WorkspaceBarShownFrames(
                primary: primary.isVisible ? primary.frame : nil,
                secondary: secondary.flatMap { $0.isVisible ? $0.frame : nil }
            )
            shellHost?.setBar(on: monitorId, hidden: !primary.isVisible || instance.model.isRetracted)
        }
        if edgeMenuRevealDisplays.contains(monitorId), revealedMenuMonitors.contains(monitorId) {
            instance.applyVisibility(false)
            return
        }
        let islands = [instance.primary, instance.secondary].compactMap { $0 }
        let hasOpenWidget = hasOpenBarWidget(on: monitorId)
        instance.model.hasOpenWidget = hasOpenWidget
        let pointer = pointer ?? controller?.currentMouseLocation()
        if lastBars.contains(where: { $0.monitor.id == monitorId && $0.revealsAtTopEdge }) {
            let monitorFrame = instance.monitor.frame
            let pointerRevealsBar = pointer.map { point in
                let atTop = (monitorFrame.minX ..< monitorFrame.maxX).contains(point.x)
                    && (0 ... 1).contains(monitorFrame.maxY - point.y)
                return atTop || (instance.primary.panel.isVisible && !instance.model.isRetracted
                    && instance.primary.containsPointer(point))
            } ?? false
            let pinned = hasOpenWidget || menuMonitorId == monitorId
                || (renameMonitorId == monitorId && renamePanel?.isVisible == true)
                || dragController.isDragging
            let show = visible && (pinned || pointerRevealsBar)
            let duration = visible && motionPolicy.animationsEnabled
                ? WorkspaceBarView.fullscreenFadeDuration(at: motionPolicy.animationSpeed) : 0
            instance.applyVisibility(show, retract: !show, duration: duration)
            if !show { closeShellSystemStats(on: monitorId) }
            return
        }
        let yieldsToMenuBar = revealedMenuMonitors.contains(monitorId) && monitorsYieldingToMenuBar.contains(monitorId)
        let pointerKeepsBarVisible = yieldsToMenuBar && instance.model.snapshot.hideItemsUntilHovered
            && pointer.map { point in
                islands.contains(where: { $0.containsPointer(point) })
            } == true
        let visible = visible && (hasOpenWidget || !yieldsToMenuBar || pointerKeepsBarVisible)
        instance.applyVisibility(visible)
        if !visible { closeShellSystemStats(on: monitorId) }
    }
}
