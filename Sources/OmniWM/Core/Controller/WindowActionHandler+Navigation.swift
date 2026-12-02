// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension WindowActionHandler {
    @discardableResult
    func navigateToWindowInternal(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        affectedWorkspaces: Set<WorkspaceDescriptor.ID> = [],
        focusOrigin: ManagedFocusOrigin = .keyboardOrProgrammatic
    ) -> Bool {
        guard let controller, let handle = controller.workspaceManager.handle(for: token) else { return false }
        let manager = controller.workspaceManager
        if focusOrigin == .pointerSelection, affectedWorkspaces.isEmpty,
           controller.settings.slideWorkspaceSwitchesFromMenuBarUntracked,
           let monitorId = manager.monitorId(for: workspaceId),
           let entry = manager.entry(for: handle), entry.workspaceId == workspaceId,
           entry.layoutReason == .standard,
           !manager.isWindowSuppressedByMacOS(token),
           !controller.isManagedWindowSuspendedForNativeFullscreen(token)
        {
            let swipe = controller.layoutRefreshController.workspaceSwipe
            if (manager.activeWorkspace(on: monitorId)?.id != workspaceId
                || swipe.pendingLiveShortcut(on: monitorId) != nil),
               swipe.animateSwitch(
                   to: workspaceId, on: monitorId, isNext: nil, focusOrigin: focusOrigin, focusedWindow: handle
               )
            {
                return true
            }
        }
        guard prepareWindowNavigation(handle: handle, workspaceId: workspaceId) else { return false }
        commitWindowNavigation(
            handle: handle, workspaceId: workspaceId,
            affectedWorkspaces: affectedWorkspaces, focusOrigin: focusOrigin, controller: controller
        )
        return true
    }

    func prepareOverviewSelection(handle: WindowHandle, workspaceId: WorkspaceDescriptor.ID) {
        guard let controller else { return }
        let workspaceManager = controller.workspaceManager
        guard workspaceManager.entry(for: handle)?.layoutReason == .standard else { return }
        let previousWorkspaceId = workspaceManager.monitorForWorkspace(workspaceId)
            .flatMap { workspaceManager.activeWorkspace(on: $0.id)?.id }
        guard prepareWindowNavigation(handle: handle, workspaceId: workspaceId, settlesMotion: true) else {
            return
        }
        controller.layoutRefreshController.requestImmediateRelayout(
            reason: .overviewMutation,
            affectedWorkspaceIds: Set([previousWorkspaceId, workspaceId].compactMap { $0 })
        )
    }

    func prepareWindowNavigation(
        handle: WindowHandle,
        workspaceId: WorkspaceDescriptor.ID,
        settlesMotion: Bool = false,
        activatesWorkspace: Bool = true
    ) -> Bool {
        let token = handle.id
        guard let controller,
              controller.workspaceManager.handle(for: token) === handle,
              let entry = controller.workspaceManager.entry(for: handle),
              entry.workspaceId == workspaceId,
              let navigationToken = navigationRoot(for: entry, controller: controller),
              !controller.workspaceManager.isWindowSuppressedByMacOS(entry.token)
        else {
            return false
        }
        let targetLayoutKind = controller.workspaceManager.activeLayoutKind(for: workspaceId)
        if targetLayoutKind == .niri, controller.niriEngine == nil {
            return false
        }

        if activatesWorkspace, workspaceId != controller.activeWorkspace()?.id {
            let wsName = controller.workspaceManager.descriptor(for: workspaceId)?.name ?? ""
            if let result = controller.workspaceManager.focusWorkspace(named: wsName) {
                _ = controller.workspaceManager.setInteractionMonitor(result.monitor.id)
                controller.syncMonitorsToNiriEngine()
            }
        }

        switch targetLayoutKind {
        case .dwindle, .tabbed:
            if !prepareDwindleNavigationTarget(navigationToken, workspaceId: workspaceId) {
                _ = controller.workspaceManager.applySessionPatch(
                    .init(
                        workspaceId: workspaceId,
                        viewportState: nil,
                        rememberedFocusToken: token,
                        plannedSeq: controller.workspaceManager.worldSeq
                    )
                )
            }
        case .niri:
            guard let engine = controller.niriEngine else { return false }
            if settlesMotion {
                settleNavigationMotion(in: workspaceId, controller: controller)
            }
            prepareNiriNavigationTarget(
                navigationToken,
                workspaceId: workspaceId,
                engine: engine,
                controller: controller
            )
        }
        return true
    }

    private func settleNavigationMotion(in workspaceId: WorkspaceDescriptor.ID, controller: WMController) {
        controller.niriLayoutHandler.cancelAnimationMotion(for: workspaceId)
        for (displayId, animatedWorkspaceId) in controller.niriLayoutHandler.scrollAnimationByDisplay
            where animatedWorkspaceId == workspaceId
        {
            controller.layoutRefreshController.stopScrollAnimation(for: displayId)
        }
    }

    private func navigationRoot(for entry: WindowState, controller: WMController) -> WindowToken? {
        guard entry.target.hostedMetadata != nil else { return entry.token }
        guard let root = controller.workspaceManager.hostedFamilyRoot(for: entry.token),
              controller.workspaceManager.entry(for: root)?.workspaceId == entry.workspaceId,
              controller.shellAppWindowManager.restoreFamilyIfMinimized(for: entry.token)
        else { return nil }
        return root
    }

    private func prepareNiriNavigationTarget(
        _ token: WindowToken, workspaceId: WorkspaceDescriptor.ID, engine: NiriLayoutEngine, controller: WMController
    ) {
        var targetState = controller.workspaceManager.niriViewportState(for: workspaceId)
        if let niriWindow = engine.findNode(for: token, in: workspaceId) {
            targetState.selectedNodeId = niriWindow.id

            if engine.findColumn(containing: niriWindow, in: workspaceId) != nil,
               let monitor = controller.workspaceManager.monitor(for: workspaceId)
            {
                let gap = controller.innerGap(for: monitor)
                let workingFrame = controller.niriWorkingFrame(for: monitor)
                let orientation = controller.settings.monitors.effectiveOrientation(for: monitor)
                controller.workspaceManager.withEngineMutationScope {
                    engine.activateWindow(niriWindow.id, in: workspaceId)
                    engine.resolvePrimaryContainerSpans(
                        in: workspaceId,
                        workingFrame: workingFrame,
                        gaps: gap,
                        orientation: orientation
                    )
                    engine.ensureProjectedSelectionVisible(
                        node: niriWindow,
                        context: .init(
                            workspaceId: workspaceId,
                            motion: .disabled,
                            workingFrame: workingFrame,
                            gaps: gap,
                            orientation: orientation
                        ),
                        state: &targetState,
                        animationConfig: nil,
                        fromContainerIndex: nil
                    )
                }
            }
        }

        _ = controller.workspaceManager.applySessionPatch(
            .init(
                workspaceId: workspaceId,
                viewportState: targetState,
                rememberedFocusToken: token,
                plannedSeq: controller.workspaceManager.worldSeq
            )
        )
    }

    private func commitWindowNavigation(
        handle: WindowHandle,
        workspaceId: WorkspaceDescriptor.ID,
        affectedWorkspaces: Set<WorkspaceDescriptor.ID>,
        focusOrigin: ManagedFocusOrigin,
        controller: WMController
    ) {
        let newestFocusIntentId = controller.intentLedger.newestFocusIntentId()
        let focusTarget: LayoutRefreshController.PostLayoutAction = { [weak controller] in
            guard let controller,
                  controller.activeWorkspace()?.id == workspaceId,
                  controller.workspaceManager.handle(for: handle.id) === handle,
                  controller.workspaceManager.entry(for: handle)?.workspaceId == workspaceId
            else {
                return
            }
            controller.focusWindow(handle.id, origin: focusOrigin)
        }
        let focusTargetIfStillCurrent: LayoutRefreshController.PostLayoutAction = { [weak controller] in
            guard let controller,
                  controller.intentLedger.newestFocusIntentId() == newestFocusIntentId
            else {
                return
            }
            focusTarget()
        }
        controller.layoutRefreshController.commitWorkspaceTransition(
            affectedWorkspaces: affectedWorkspaces,
            reason: .workspaceTransition,
            postLayoutGateWorkspaceIds: [workspaceId],
            postLayout: focusTarget,
            postLayoutInvalidated: focusTargetIfStillCurrent
        )
    }

    func prepareDwindleNavigationTarget(
        _ token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        guard let controller,
              controller.workspaceManager.activeLayoutKind(for: workspaceId).usesGroupedTiles,
              let entry = controller.workspaceManager.entry(for: token),
              entry.workspaceId == workspaceId,
              entry.mode == .tiling,
              entry.layoutReason == .standard,
              controller.dwindleEngine?.findNode(for: token, in: workspaceId) != nil
        else {
            return false
        }

        return controller.dwindleLayoutHandler.activateWindow(
            token,
            in: workspaceId,
            layoutRefresh: false,
            focusAfterLayout: false
        ) != .missing
    }
}
