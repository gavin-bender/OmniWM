// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension DwindleLayoutHandler {
    func focusNeighbor(direction: Direction, in workspaceId: WorkspaceDescriptor.ID? = nil) -> Bool {
        guard let controller else { return false }
        var didMove = false
        withDwindleContext(in: workspaceId) { engine, wsId in
            if controller.workspaceManager.activeLayoutKind(for: wsId) != .tabbed, focusGroupMember(
                direction: direction,
                wraps: false,
                engine: engine,
                workspaceId: wsId
            ) {
                didMove = true
                return
            }
            let previousSelection = engine.selectedNode(in: wsId)
            guard let token = engine.moveFocus(direction: direction, in: wsId) else { return }
            guard !controller.isManagedWindowSuppressedByMacOS(token) else {
                engine.setSelectedNode(previousSelection, in: wsId)
                controller.layoutRefreshController.requestLayoutCommandRelayout(
                    affectedWorkspaceIds: [wsId]
                )
                return
            }
            didMove = true
            if controller.workspaceManager.hiddenState(for: token) != nil {
                commitGroupSelection(token, workspaceId: wsId, focusAfterLayout: true)
                return
            }
            _ = controller.workspaceManager.applySessionPatch(
                .init(
                    workspaceId: wsId,
                    viewportState: nil,
                    rememberedFocusToken: token,
                    plannedSeq: controller.workspaceManager.worldSeq
                )
            )
            controller.focusWindow(token)
            controller.layoutRefreshController.requestLayoutCommandRelayout(
                affectedWorkspaceIds: [wsId]
            )
        }
        return didMove
    }

    func wrapGroupFocus(direction: Direction, in workspaceId: WorkspaceDescriptor.ID? = nil, startingAt token: WindowToken? = nil) -> Bool {
        var didMove = false
        withDwindleContext(in: workspaceId) { engine, workspaceId in
            didMove = focusGroupMember(
                startingAt: token, direction: direction,
                wraps: true,
                engine: engine,
                workspaceId: workspaceId
            )
        }
        return didMove
    }

    @discardableResult
    func activateWindow(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        origin: ManagedFocusOrigin = .keyboardOrProgrammatic,
        layoutRefresh: Bool = true,
        focusAfterLayout: Bool = true,
        isFocusRestoration: Bool = false
    ) -> DwindleWindowActivationOutcome {
        guard let controller,
              let engine = controller.dwindleEngine,
              let entry = controller.workspaceManager.entry(for: token),
              entry.workspaceId == workspaceId,
              entry.mode == .tiling,
              entry.layoutReason == .standard,
              !controller.isManagedWindowSuppressedByMacOS(token)
        else {
            return .missing
        }

        let outcome = controller.workspaceManager.withEngineMutationScope {
            engine.activateWindowOutcome(token, in: workspaceId)
        }
        guard outcome != .missing else { return .missing }
        _ = controller.workspaceManager.applySessionPatch(
            .init(
                workspaceId: workspaceId,
                viewportState: nil,
                rememberedFocusToken: token,
                plannedSeq: controller.workspaceManager.worldSeq
            )
        )

        let requiresLayout = outcome == .activated || controller.workspaceManager.hiddenState(for: token) != nil
        if requiresLayout, layoutRefresh {
            let postLayout: LayoutRefreshController.PostLayoutAction = { [weak self] in
                self?.completeGroupSelectionAfterReveal(
                    token,
                    workspaceId: workspaceId,
                    focusAfterLayout: focusAfterLayout,
                    focusOrigin: origin,
                    isFocusRestoration: isFocusRestoration
                )
            }
            controller.layoutRefreshController.requestLayoutCommandRelayout(
                affectedWorkspaceIds: [workspaceId],
                postLayout: postLayout
            )
        } else {
            if focusAfterLayout {
                controller.focusWindow(token, origin: origin, isFocusRestoration: isFocusRestoration)
            }
            if layoutRefresh {
                controller.surfaceReconciler.noteWorldChanged()
            }
        }
        return outcome
    }
}
