// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension WorkspaceManager {
    func commitWorkspaceMonitorMove(
        _ workspace: WorkspaceDescriptor,
        from sourceMonitorId: Monitor.ID,
        to targetMonitor: Monitor,
        monitorSessions nextMonitorSessions: [Monitor.ID: MonitorSession],
        floatingStates: [WindowToken: FloatingState],
        transfersManagedFocus: Bool
    ) {
        let workspaceId = workspace.id
        removeAnimationMotions(for: [workspaceId])
        commitWorldEvent(
            .userCommand(
                workspaceId: workspaceId,
                label: "workspace_monitor_move",
                source: .command
            ),
            monitors: monitors,
            preMutate: {
                if self.activeLayoutKind(for: workspaceId) == .tabbed,
                   let sourceMonitor = self.monitor(byId: sourceMonitorId) {
                    self.dwindleEngine?.relocateTabbedGroups(
                        in: workspaceId, from: sourceMonitor.visibleFrame, to: targetMonitor.visibleFrame
                    )
                }
                self.workspaceCatalog.storeRelocatedWorkspace(workspace)
                self.pendingRuntimeMonitorOverrideClearWorkspaceIds.remove(workspaceId)
                self.applyWorkspaceMonitorRelocation(
                    WorkspaceMonitorRelocation(
                        workspaceId: workspaceId,
                        targetMonitor: targetMonitor,
                        floatingStates: floatingStates
                    ),
                    sessions: nextMonitorSessions,
                    transferInteraction: transfersManagedFocus
                )
                self.invalidateWorkspaceProjectionCaches()
            },
            resolvePlan: { plan, _, _ in plan }
        )
    }
}
