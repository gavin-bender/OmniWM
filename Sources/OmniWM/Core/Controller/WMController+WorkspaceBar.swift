// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import OmniWMIPC

enum TopBarMode {
    case native, omniWM, hidden

    var next: Self {
        switch self {
        case .native: .omniWM
        case .omniWM: .hidden
        case .hidden: .native
        }
    }
}

extension WMController {
    var currentTopBarMode: TopBarMode {
        if let topBarMode { return topBarMode }
        if let monitor = monitorForInteraction(),
           isWorkspaceBarEnabled(on: monitor, resolved: settings.workspaceBar.resolved(for: monitor))
        {
            return .omniWM
        }
        return workspaceBarManager.menuBarHold?.nativeAutoHideEnabled == true ? .hidden : .native
    }

    func setTopBarMode(_ mode: TopBarMode) {
        topBarMode = mode
        hiddenWorkspaceBarMonitorIds.removeAll()
        hiddenBarController.dismissPanel()
        workspaceBarManager.updateMenuBarHold(on: workspaceManager.monitors)
        cachedMonitorLayout = nil
        workspaceManager.invalidateAllLayouts()
        layoutRefreshController.requestRelayout(reason: .monitorSettingsChanged)
        surfaceReconciler.noteWorldChanged()
        syncWorkspaceBarRevealMonitor()
    }

    @discardableResult
    func toggleWorkspaceBarVisibility() -> Bool {
        pruneHiddenWorkspaceBarMonitorIds()

        guard let monitor = monitorForInteraction() else { return false }
        let resolved = settings.workspaceBar.resolved(for: monitor)
        guard topBarMode == .omniWM || resolved.enabled else { return false }

        if hiddenWorkspaceBarMonitorIds.contains(monitor.id) {
            hiddenWorkspaceBarMonitorIds.remove(monitor.id)
        } else {
            hiddenWorkspaceBarMonitorIds.insert(monitor.id)
        }

        cachedMonitorLayout = nil
        workspaceManager.invalidateAllLayouts()
        layoutRefreshController.requestRelayout(reason: .monitorSettingsChanged)
        surfaceReconciler.noteWorldChanged()
        hiddenBarController.dismissPanel()
        return true
    }

    @discardableResult
    func synchronizeWorkspaceBarIconOverrides(
        forceReload: Bool = false,
        forceReloadBundleId: String? = nil
    ) -> Bool {
        guard workspaceBarIconResolver.synchronize(
            overrides: settings.workspaceBar.iconOverrides,
            forceReload: forceReload,
            forceReloadBundleId: forceReloadBundleId
        ) else {
            return false
        }
        workspaceBarIconResolutionRevision += 1
        workspaceBarManager.refreshShellIcons()
        return true
    }

    func syncWorkspaceBarRevealMonitor() {
        guard hasStartedServices,
              settings.workspaceBar.resolvedRevealModifier != .off,
              workspaceBarRefreshIsEnabled
        else {
            workspaceBarRevealMonitor.stop()
            return
        }

        workspaceBarRevealMonitor.start(
            modifier: settings.workspaceBar.resolvedRevealModifier,
            holdMilliseconds: settings.workspaceBar.resolvedRevealHoldMilliseconds
        )
    }

    func setWorkspaceBarRevealHeld(_ revealed: Bool) {
        guard isWorkspaceBarRevealHeld != revealed else { return }
        workspaceBarManager.refreshAutoHide()
        isWorkspaceBarRevealHeld = revealed
        surfaceReconciler.noteWorldChanged()
    }

    func resetWorkspaceBarReveal() {
        workspaceBarRevealMonitor.resetReveal()
    }

    func pruneHiddenWorkspaceBarMonitorIds() {
        cachedMonitorLayout = nil
        hiddenWorkspaceBarMonitorIds = hiddenWorkspaceBarMonitorIds.filter { monitorId in
            guard let monitor = workspaceManager.monitor(byId: monitorId) else { return false }
            return settings.workspaceBar.resolved(for: monitor).enabled
        }
    }

    func cleanupUIOnStop() {
        topBarMode = nil
        niriEdgePictures.reset()
        windowSwitcherControllerStorage?.dismiss()
        workspaceBarRevealMonitor.stop()
        workspaceBarManager.cleanup()
    }

    var workspaceBarRefreshIsEnabled: Bool {
        topBarMode.map { $0 == .omniWM } ?? settings.workspaceBar.enabled
    }

    var statusBarRefreshIsEnabled: Bool {
        statusBarController != nil && (settings.statusBar.showWorkspaceName || settings.statusBar.showLayout)
    }

    var hasWindowOrLayoutEventSubscribers: Bool {
        ipcApplicationBridge?.hasSubscribers(for: .windowsChanged) == true
            || ipcApplicationBridge?.hasSubscribers(for: .layoutChanged) == true
    }

    var hasWorkspaceBarDataConsumers: Bool {
        workspaceBarRefreshIsEnabled
            || statusBarRefreshIsEnabled
            || ipcApplicationBridge?.hasSubscribers(for: .workspaceBar) == true
            || hasWindowOrLayoutEventSubscribers
    }

    func setSuppressMacOSDynamicIsland(_ enabled: Bool) {
        guard settings.island.suppressMacOSDynamicIsland != enabled else { return }
        settings.island.suppressMacOSDynamicIsland = enabled
        workspaceBarManager.updateMenuBarHold(on: workspaceManager.monitors)
        updateWorkspaceBarSettings()
    }

    func setWorkspaceBarEnabled(_ enabled: Bool) {
        topBarMode = nil
        if settings.workspaceBar.enabled != enabled {
            settings.workspaceBar.enabled = enabled
        }
        pruneHiddenWorkspaceBarMonitorIds()
        workspaceBarManager.setup(controller: self, settings: settings)
        if !enabled {
            workspaceBarManager.cleanup(keepingShell: settings.island.enabled)
            if settings.island.suppressMacOSDynamicIsland {
                workspaceBarManager.updateMenuBarHold(on: workspaceManager.monitors)
            }
        }
        workspaceManager.invalidateAllLayouts()
        layoutRefreshController.requestRelayout(reason: .monitorSettingsChanged)
        surfaceReconciler.noteWorldChanged()
        syncWorkspaceBarRevealMonitor()
        hiddenBarController.dismissPanel()
        updateHiddenBarSettings()
    }

    func requestWorkspaceBarRefresh() {
        surfaceReconciler.noteWorldChanged()
    }

    func updateWorkspaceBarNotificationBadgeSettings() {
        workspaceBarManager.syncNotificationBadges()
    }

    func refreshStatusBar() {
        statusBarController?.refreshWorkspaces()
    }

    func activeStatusBarWorkspaceSummary() -> StatusBarWorkspaceSummary? {
        guard let monitor = monitorForInteraction(),
              let workspace = workspaceManager.activeWorkspace(on: monitor.id)
        else {
            return nil
        }

        let focusedAppName: String? = if let focusedToken = workspaceManager.selectedManagedToken,
                                         workspaceManager.workspace(for: focusedToken) == workspace.id
        {
            resolvedAppInfo(for: focusedToken.pid)?.name
        } else {
            nil
        }

        return StatusBarWorkspaceSummary(
            monitorId: monitor.id,
            workspaceLabel: settings.workspaces.displayName(for: workspace.name),
            workspaceRawName: workspace.name,
            focusedAppName: focusedAppName,
            layout: workspaceManager.activeLayoutKind(for: workspace.id)
        )
    }

    func updateWorkspaceBarSettings(forceIconReload: Bool = false) {
        updateWorkspaceBarNotificationBadgeSettings()
        workspaceBarManager.syncHoverPreview(controller: self, settings: settings)
        synchronizeWorkspaceBarIconOverrides(
            forceReload: forceIconReload
        )
        pruneHiddenWorkspaceBarMonitorIds()
        workspaceManager.invalidateNiriCachedPrimarySpans()
        workspaceManager.invalidateAllLayouts()
        layoutRefreshController.requestRelayout(reason: .monitorSettingsChanged)
        surfaceReconciler.noteWorldChanged()
        windowActionHandlerStorage?.refreshOverviewProjection(affectedWorkspaceIds: [])
        syncWorkspaceBarRevealMonitor()
        hiddenBarController.dismissPanel()
    }

    func updateWorkspaceBarIconOverride(bundleId: String, forceReload: Bool) {
        guard synchronizeWorkspaceBarIconOverrides(
            forceReloadBundleId: forceReload ? bundleId : nil
        ) else {
            return
        }
        surfaceReconciler.noteWorldChanged()
    }

    func refreshUnavailableWorkspaceBarIconOverride(bundleId: String?) {
        guard let bundleId,
              let resolution = workspaceBarIconResolver.overrideResolution(for: bundleId),
              resolution.image == nil,
              case .bundleResource = resolution.source
        else {
            return
        }

        guard synchronizeWorkspaceBarIconOverrides(
            forceReloadBundleId: bundleId
        ) else {
            return
        }
        surfaceReconciler.noteWorldChanged()
    }

    func updateWorkspaceBarAppearance() {
        workspaceBarManager.updateAppearance()
    }

    func workspaceBarProjection(
        for monitor: Monitor,
        projection options: WorkspaceBarProjectionOptions
    ) -> WorkspaceBarProjection {
        WorkspaceBarDataSource(
            workspaceManager: workspaceManager,
            appInfoCache: appInfoCache,
            iconResolver: workspaceBarIconResolver,
            settings: settings
        ).workspaceBarProjection(
            for: monitor,
            options: options,
            focusedToken: workspaceManager.selectedManagedToken
        )
    }

    func focusWorkspaceFromBar(id workspaceId: WorkspaceDescriptor.ID) {
        windowActionHandler.focusWorkspaceFromBar(id: workspaceId, focusOrigin: .pointerSelection)
    }

    func focusWindowFromBar(handle: WindowHandle) {
        windowActionHandler.focusWindowFromBar(handle: handle, focusOrigin: .pointerSelection)
    }

    @discardableResult
    func activateScratchpadFromBar(index: ScratchpadIndex, on monitorId: Monitor.ID?) -> ExternalCommandResult {
        if workspaceManager.revealedScratchpadIndex() != index {
            let hiddenAppHandles = workspaceManager.scratchpadMembers(in: index).compactMap { token in
                workspaceManager.entry(for: token).flatMap {
                    workspaceManager.isAppHidden(pid: $0.pid) ? workspaceManager.handle(for: token) : nil
                }
            }
            if let handle = hiddenAppHandles.first,
               windowActionHandler.revealScratchpadFromBar(
                   handle: handle,
                   index: index,
                   monitorId: monitorId
               )
            {
                return .executed
            }
        }

        if let monitorId {
            _ = workspaceManager.setInteractionMonitor(monitorId)
        }
        return toggleScratchpad(index, on: monitorId, focusOrigin: .pointerSelection)
    }

    func publishWorkspaceDataChanges(from previous: DesiredSurfaceScene, to desired: DesiredSurfaceScene) {
        let channels = Self.workspaceDataChannels(from: previous, to: desired)
        if channels.contains(.workspaceBar), statusBarRefreshIsEnabled {
            refreshStatusBar()
        }
        guard !channels.isEmpty, let ipcApplicationBridge else { return }
        Task {
            for channel in channels {
                await ipcApplicationBridge.publishEvent(channel)
            }
        }
    }

    static func workspaceDataChannels(
        from previous: DesiredSurfaceScene,
        to desired: DesiredSurfaceScene
    ) -> [IPCSubscriptionChannel] {
        if desired.bars != previous.bars {
            return [.workspaceBar, .windowsChanged, .layoutChanged]
        }
        guard desired.niriColumns != previous.niriColumns else { return [] }
        var channels: [IPCSubscriptionChannel] = []
        if desired.niriColumns.mapValues(\.columnIndexByToken) != previous.niriColumns.mapValues(\.columnIndexByToken) {
            channels.append(.windowsChanged)
        }
        if desired.niriColumns.mapValues(\.viewport) != previous.niriColumns.mapValues(\.viewport)
            || desired.niriColumns.mapValues(\.displayModes) != previous.niriColumns.mapValues(\.displayModes)
        {
            channels.append(.layoutChanged)
        }
        return channels
    }

    func isWorkspaceBarEnabled(on monitor: Monitor, resolved: ResolvedBarSettings) -> Bool {
        (topBarMode.map { $0 == .omniWM } ?? resolved.enabled) && !hiddenWorkspaceBarMonitorIds.contains(monitor.id)
    }

    func desktopWorkspace(on monitor: Monitor) -> WorkspaceDescriptor? {
        guard workspaceManager.spaceTopology.isDisplayShowingFullscreenSpace(on: monitor) != true else { return nil }
        return workspaceManager.activeWorkspaceOrFirst(on: monitor.id)
    }

    func isImmersive(on monitor: Monitor) -> Bool {
        !immersiveWorkspaceIds.isEmpty && desktopWorkspace(on: monitor).map { immersiveWorkspaceIds.contains($0.id) } == true
    }

    func workspaceBarPresentation(for monitor: Monitor) -> ResolvedBarSettings {
        var resolved = settings.workspaceBar.resolved(for: monitor)
        if !monitor.hasNotch, isImmersive(on: monitor) {
            resolved.position = .overlappingMenuBar
            resolved.fullWidth = true
            resolved.notchMode = .off
            resolved.fullWidthNotchMode = .off
            resolved.yOffset = 0
            resolved.yieldToNativeMenuBar = false
        }
        return resolved
    }

    func isWorkspaceBarConfiguredVisible(on monitor: Monitor, resolved: ResolvedBarSettings) -> Bool {
        guard isWorkspaceBarEnabled(on: monitor, resolved: resolved) else { return false }
        return topBarMode == .omniWM || !resolved.autoHide || isWorkspaceBarRevealHeld
            || isImmersive(on: monitor)
            || workspaceBarManager.hasOpenBarWidget(on: monitor.id)
            || workspaceBarManager.isPointerRevealed(on: monitor.id)
    }

    func isWorkspaceBarVisible(on monitor: Monitor, resolved: ResolvedBarSettings? = nil) -> Bool {
        let effective = resolved ?? settings.workspaceBar.resolved(for: monitor)
        guard isWorkspaceBarConfiguredVisible(on: monitor, resolved: effective) else { return false }
        return !isWorkspaceBarSuppressedByNativeFullscreen(on: monitor, resolved: effective)
    }

    func canAutoHideWorkspaceBar(on monitor: Monitor, resolved: ResolvedBarSettings) -> Bool {
        topBarMode != .omniWM && resolved.autoHide && isWorkspaceBarEnabled(on: monitor, resolved: resolved)
            && !isImmersive(on: monitor)
            && !isWorkspaceBarSuppressedByNativeFullscreen(on: monitor, resolved: resolved)
    }

    private func isWorkspaceBarSuppressedByNativeFullscreen(
        on monitor: Monitor,
        resolved: ResolvedBarSettings
    ) -> Bool {
        guard settings.workspaceBar.resolvedHideInNativeFullscreen || resolved.notchMode == .fillLeftOfNotch
            || WorkspaceBarGeometry.nativeIslandGap(on: monitor, resolved: resolved) != nil else {
            return false
        }
        let topology = workspaceManager.spaceTopology
        guard topology.isPopulated else { return false }
        return topology.isDisplayShowingFullscreenSpace(on: monitor) == true
    }
}
