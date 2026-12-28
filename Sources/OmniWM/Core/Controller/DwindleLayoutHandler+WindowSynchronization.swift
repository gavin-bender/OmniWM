// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension DwindleLayoutHandler {
    func prepareRelayoutTransition(
        snapshot: DwindleWorkspaceSnapshot,
        engine: DwindleLayoutEngine,
        now: TimeInterval
    ) -> DwindleFrameTransition {
        var previousTargetFrames = engine.currentFrames(in: snapshot.workspaceId)
        var oldFrames = engine.presentedFrames(in: snapshot.workspaceId, at: now)
        engine.consumePendingMovementFrameSeeds(
            in: snapshot.workspaceId,
            oldFrames: &oldFrames,
            previousTargetFrames: &previousTargetFrames
        )
        let windowTokens = snapshot.windows.map(\.token)
        let fallbackPlacements = restoreInitialDwindlePlacementsIfNeeded(
            windowTokens: windowTokens,
            engine: engine,
            workspaceId: snapshot.workspaceId
        )
        let isTabbed = controller?.workspaceManager.activeLayoutKind(for: snapshot.workspaceId) == .tabbed
        let previousSelection = engine.projectedActiveToken(in: snapshot.workspaceId)
        for window in snapshot.windows {
            engine.updateWindowConstraints(for: window.token, constraints: window.constraints)
        }
        let removedTokens = engine.syncWindows(
            windowTokens,
            in: snapshot.workspaceId,
            focusedToken: snapshot.preferredFocusToken,
            bootstrapScreen: snapshot.monitor.workingFrame,
            bootstrapBorderSafeFillScreen: snapshot.monitor.borderSafeFillFrame,
            bootstrapFullscreenScreen: snapshot.monitor.fullscreenLayoutFrame,
            fallbackPlacements: fallbackPlacements
        )

        if isTabbed {
            engine.synchronizeTabbedGroups(tokens: windowTokens, preferred: snapshot.preferredFocusToken,
                                          previousSelection: previousSelection, in: snapshot.workspaceId) { token in
                guard let controller, let entry = controller.workspaceManager.entry(for: token),
                      entry.hiddenState == nil,
                      let frame = controller.mouseEventHandler.fastNativeWindowFrame(for: entry),
                      frame.intersection(snapshot.monitor.workingFrame).width > 40 else { return nil }
                return frame
            }
        }

        let newFrames = engine.calculateLayout(
            for: snapshot.workspaceId,
            screen: isTabbed ? snapshot.monitor.visibleFrame : snapshot.monitor.workingFrame,
            borderSafeFillScreen: snapshot.monitor.borderSafeFillFrame,
            fullscreenScreen: snapshot.monitor.fullscreenLayoutFrame,
            tabBarTop: snapshot.monitor.tabbedWorkingFrame.maxY,
            touchMovedTab: controller?.mouseEventHandler.touchMovedTab
        )
        if !removedTokens.isEmpty {
            controller?.windowActionHandler.refreshOverviewProjection(
                affectedWorkspaceIds: [snapshot.workspaceId],
                selectedToken: engine.projectedActiveToken(in: snapshot.workspaceId)
            )
        }

        return DwindleFrameTransition(
            oldFrames: oldFrames,
            previousTargetFrames: previousTargetFrames,
            newFrames: newFrames
        )
    }

    private func restoreInitialDwindlePlacementsIfNeeded(
        windowTokens: [WindowToken],
        engine: DwindleLayoutEngine,
        workspaceId: WorkspaceDescriptor.ID
    ) -> [WindowToken: PersistedDwindlePlacement] {
        guard let manager = controller?.workspaceManager else { return [:] }
        var placements: [WindowToken: PersistedDwindlePlacement] = [:]
        for token in windowTokens {
            guard let placement = manager.withEntry(token, { $0.restoreIntent?.dwindlePlacement }) ?? nil
            else { continue }
            placements[token] = placement
        }
        let restored = engine.restoreInitialPlacements(placements, matching: windowTokens, in: workspaceId) { token in
            manager.withEntry(token) { $0.restoreIntent?.isOffSavedDwindlePath == true } == true
        }
        return restored ? [:] : placements
    }
}
