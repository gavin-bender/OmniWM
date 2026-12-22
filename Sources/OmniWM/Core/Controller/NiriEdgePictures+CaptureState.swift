// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension WMController {
    func observePictureCaptureState(
        _ pictures: NiriEdgePictures,
        permission: ScreenCapturePermissionMonitor = .shared,
        previewMode: PreviewCaptureMode = .current
    ) {
        workspaceManager.withEngineMutationScope {
            niriEngine?.edgePicturesAvailable = previewMode.usesRealWindows || permission.isGranted
        }
        let previews = PreviewCaptureCoordinator.shared
        let permissionObserver = permission.addChangeObserver { [weak self, weak pictures] granted in
            guard previewMode.allowsCapture else { return }
            pictures?.reset()
            guard let self else { return }
            workspaceManager.withEngineMutationScope {
                niriEngine?.edgePicturesAvailable = granted
            }
            let workspaces = Set(workspaceManager.monitors.compactMap { monitor -> WorkspaceDescriptor.ID? in
                guard settings.monitors.effectiveOrientation(for: monitor) == .vertical
                    || settings.niri.showSharedEdgePreviews
                else { return nil }
                guard let workspaceId = workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id,
                      workspaceManager.activeLayoutKind(for: workspaceId) == .niri
                else { return nil }
                return workspaceId
            })
            guard !workspaces.isEmpty else { return }
            layoutRefreshController.requestRelayout(reason: .layoutConfigChanged, affectedWorkspaceIds: workspaces)
        }
        pictures.handleMemoryPressure(previews.isUnderMemoryPressure)
        let pressureObserver = previews.addMemoryPressureObserver { [weak pictures] underPressure in
            pictures?.handleMemoryPressure(underPressure)
        }
        pictures.removeCaptureObservers = {
            permission.removeChangeObserver(permissionObserver)
            previews.removeMemoryPressureObserver(pressureObserver)
        }
    }
}
