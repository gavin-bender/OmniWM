// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import OmniWMIPC
import SwiftUI

@MainActor
final class WorkspaceBarManager {
    var screenProvider: @MainActor (CGDirectDisplayID) -> NSScreen? = { displayId in
        NSScreen.screens.first(where: { $0.displayId == displayId })
    }

    var panelFactory: @MainActor @Sendable () -> WorkspaceBarPanel = {
        WorkspaceBarPanel.defaultPanel()
    }

    var frameApplier: @MainActor @Sendable (WorkspaceBarPanel, NSRect) -> Void = { panel, frame in
        panel.setFrame(frame, display: true)
    }

    private(set) var barsByMonitor: [Monitor.ID: WorkspaceBarInstance] = [:]
    weak var controller: WMController?
    private weak var settings: SettingsStore?
    let menuPresenter = WorkspaceBarMenuPresenter()
    var renamePanel: WorkspaceBarRenamePanel?
    var menuMonitorId: Monitor.ID?
    var renameMonitorId: Monitor.ID?
    let dragController = WorkspaceBarDragController()
    var autoHideTargets: [WorkspaceBarAutoHideTarget] = []
    var autoHideState = WorkspaceBarAutoHideState()
    let autoHideDelays = WorkspaceBarAutoHideDelays()
    var hoverPreview: WorkspaceBarHoverPreviewController?
    let notificationBadges: WorkspaceBarBadgeService
    var notificationBadgeTargetsByMonitor: [Monitor.ID: Set<String>] = [:]
    var shellBadgeDemand = false
    var shellBadgeTargets: Set<String> = []
    var wallpaperRefresh: Task<Void, Never>?
    var wallpaperLayoutRefresh: Task<Void, Never>?
    var wallpaperSamples: WorkspaceBarWallpaperSamples?
    let nativeBackdropWallpapers = OverviewWallpaperCache()
    let motionPolicy: MotionPolicy
    private let surfaceCoordinator = SurfaceCoordinator.shared
    private var hiddenBarJoin: HiddenBarPanelPlacement.Join?
    var shellHost: ShellWidgetHost?
    let shellPermissions = ShellNetworkPermissions()
    let spectrum = AudioSpectrumMonitor()
    lazy var lyrics = LyricsController(permissions: shellPermissions)
    var commandPaletteResources: ShellResources?
    var commandPaletteColorsObserver: NSObjectProtocol?
    var commandPaletteConfigCache: ShellConfig?
    var shellPermissionPrompts: ShellPermissionPrompts?
    private let configDirectory: URL
    lazy var shellConfiguration = ShellConfigurationCoordinator(
        shellDirectory: ShellWidgetHost.shellDirectory(in: configDirectory),
        onDefaultsUpdated: Self.presentReplacedShellDefaults
    ) { [weak self] config in
        self?.shellConfigurationSaved(config)
    }

    var shellEdgeHover = ShellEdgeHover()
    var shellVars: [String: String] = [:]
    var shellItemIcons: [String: NSImage] = [:]
    lazy var browserFavicons = WorkspaceBarBrowserFavicons { [weak self] id in
        self?.shellHost?.windowIconDidChange(id)
    }
    var shellCompactedScratchpads: [Monitor.ID: Set<Int>] = [:]
    var lastBars: [DesiredBarSurface] = []
    var lastIslands: [DesiredIslandSurface] = []
    let shellSessionToken = UUID().uuidString
    var shellPreview: ShellPreview?
    var shellDrag = ShellDragState()
    var shellHiddenBarBitmaps: Set<String> = []
    var retiredShellHiddenBarBitmaps: Set<String> = []
    let shellMenuBarApps = ShellMenuBarApps()
    var menuBarHold: MenuBarAutohideHold?
    let nativeMenuBarReveal = NativeMenuBarReveal()
    var monitorsYieldingToMenuBar: Set<Monitor.ID> = []
    var nativeIslandMenuRevealDisplays: Set<Monitor.ID> = []
    var nativeIslandMenuRevealMonitor: Monitor.ID?
    var overlayWindows: [Monitor.ID: Int] = [:]
    let overlayMonitor = NativeMenuBarReveal()
    var mouseMenuRevealMonitor: Monitor.ID?
    var revealedMenuMonitors: Set<Monitor.ID> = []

    isolated deinit {
        wallpaperRefresh?.cancel()
        wallpaperLayoutRefresh?.cancel()
        if let commandPaletteColorsObserver {
            NotificationCenter.default.removeObserver(commandPaletteColorsObserver)
        }
    }

    init(
        configDirectory: URL,
        motionPolicy: MotionPolicy,
        notificationBadges: WorkspaceBarBadgeService = WorkspaceBarBadgeService()
    ) {
        self.configDirectory = configDirectory
        self.motionPolicy = motionPolicy
        self.notificationBadges = notificationBadges
    }

    func setup(controller: WMController, settings: SettingsStore) {
        self.controller = controller
        self.settings = settings
        controller.hiddenBarController.shellDrawer = makeShellHiddenBarDrawer()
        settings.liveShellNamesForHotkeys = { [weak self] in
            self?.shellHost?.toggleNames ?? []
        }
        settings.shellPermissions.onDecisionsChange = { [weak self, weak settings] in
            guard let settings else { return }
            self?.updateShellPermissions(settings)
        }
        if shellPermissionPrompts == nil {
            shellPermissionPrompts = ShellPermissionPrompts(settings: settings.shellPermissions) { [weak self] in
                ShellPermissionPromptPanel.present(
                    $0, title: self?.shellPermissionTitle(of: $0.principal) ?? $0.principal.name, answer: $1
                )
            }
        }
        configureDragController(controller: controller)
        syncHoverPreview(controller: controller, settings: settings)
    }

    func apply(_ bars: [DesiredBarSurface]) {
        guard let controller, let settings else { return }

        updateMenuBarRevealTracking(bars)
        prepareShell(for: bars, settings: settings)
        var staleMonitorIds = Set(barsByMonitor.keys)
        for bar in bars where bar.isRetained {
            staleMonitorIds.remove(bar.monitor.id)
            let resolved = controller.workspaceBarPresentation(for: bar.monitor)
            guard bar.snapshot.orientation == resolved.position.orientation else { continue }
            let snapshot = shellSnapshot(for: bar)
            if let existing = barsByMonitor[bar.monitor.id] {
                if !updateBarForMonitor(bar.monitor, snapshot: snapshot, resolved: resolved, instance: existing) {
                    removeBarForMonitor(bar.monitor.id)
                    createBarForMonitor(bar.monitor, snapshot: snapshot, resolved: resolved)
                }
            } else {
                createBarForMonitor(bar.monitor, snapshot: snapshot, resolved: resolved)
            }
            applyVisibility(bar.visible, on: bar.monitor.id)
        }

        for monitorId in staleMonitorIds {
            removeBarForMonitor(monitorId)
        }
        updateWallpaperMonitoring()
        updateNotificationBadgeTargets(bars)
        dragController.barsDidUpdate()
        refreshShellDrag()
        hoverPreview?.targetsDidChange { [weak self] key in
            self?.shellHoverTarget(for: key)
        }
        updateShellHiddenBarPlacement()
        rebuildAutoHideTargets()
        updateMenuBarHold(on: bars.map(\.monitor))
    }

    func updateAppearance() {
        guard let settings else { return }
        refreshShellBarColors(settings)
        for instance in barsByMonitor.values { refreshNativeBackdrop(for: instance) }
    }

    private func createBarForMonitor(
        _ monitor: Monitor,
        snapshot: WorkspaceBarSnapshot,
        resolved: ResolvedBarSettings
    ) {
        guard controller != nil else { return }

        let model = WorkspaceBarModel(snapshot: snapshot)
        model.hiddenBarJoinEdge = hiddenBarJoinEdge(on: monitor.id)
        let measurementView = NSHostingView(rootView: WorkspaceBarMeasurementView(snapshot: snapshot))
        let screen = screenProvider(monitor.displayId)
        let panel = makePanel(screen: screen)
        let primary = WorkspaceBarIslandPanel(
            panel: panel,
            rootView: makeBarView(model: model, slice: .all, monitorId: monitor.id),
            resolved: resolved,
            monitor: monitor
        )

        primary.overlayWindowNumber = overlayWindows[monitor.id]
        let instance = WorkspaceBarInstance(
            monitor: monitor,
            primary: primary,
            measurementView: measurementView,
            model: model,
            screenDisplayId: screen?.displayId
        )
        barsByMonitor[monitor.id] = instance

        instance.applyCurrentAppearance()
        updateBarFrameAndPosition(for: monitor, resolved: resolved, snapshot: snapshot, instance: instance)
        surfaceCoordinator.register(
            window: primary.panel,
            id: instance.surfaceId(),
            policy: WorkspaceBarInstance.surfacePolicy
        )
    }

    private func updateBarForMonitor(
        _ monitor: Monitor,
        snapshot: WorkspaceBarSnapshot,
        resolved: ResolvedBarSettings,
        instance: WorkspaceBarInstance
    ) -> Bool {
        let screen = screenProvider(monitor.displayId)
        guard instance.updateMonitor(monitor, screen: screen) else { return false }

        instance.updateSnapshot(snapshot)
        let geometry = WorkspaceBarGeometry.resolve(monitor: monitor, resolved: resolved, isVisible: true)
        let canFadeGap = motionPolicy.animationsEnabled
            && geometry.fullscreenBackgroundExtension(monitor: monitor, resolved: resolved) > 0
        instance.updateFullscreenBackgroundExtension(
            fadeDuration: canFadeGap ? WorkspaceBarView.fullscreenFadeDuration(at: motionPolicy.animationSpeed) : 0
        ) { [weak self, weak instance] in
            guard let self, let instance, barsByMonitor[instance.monitorId] === instance, let controller else { return }
            let monitor = instance.monitor
            updateBarFrameAndPosition(
                for: monitor, resolved: controller.workspaceBarPresentation(for: monitor),
                snapshot: instance.model.snapshot, instance: instance
            )
            rebuildAutoHideTargets()
        }
        instance.applyCurrentAppearance()
        instance.applyPanelSettings(resolved: resolved)
        updateBarFrameAndPosition(for: monitor, resolved: resolved, snapshot: snapshot, instance: instance)
        return true
    }

    private func makePanel(screen: NSScreen?) -> WorkspaceBarPanel {
        let panel = panelFactory()
        panel.targetScreen = screen
        panel.widgetProfile = { [weak self] in self?.shellHost?.config.profile }
        panel.moveWidget = { [weak self] profile, name, anchor, after in
            guard let self else { return }
            Task {
                do {
                    try await shellConfiguration.editBar(profile: profile) { layout in
                        layout.move(name, relativeTo: anchor, after: after)
                    }
                } catch {
                    Log.shell.error("Failed to save the bar widget layout: \(error.localizedDescription)")
                }
            }
        }
        panel.onPress = { [weak self] in
            guard let self else { return }
            dragController.cancel()
            hoverPreview?.dismiss(suppressing: shellPreview?.key)
        }
        return panel
    }

    private func makeBarView(
        model: WorkspaceBarModel,
        slice: WorkspaceBarIslandSlice,
        monitorId: Monitor.ID
    ) -> WorkspaceBarView {
        WorkspaceBarView(
            model: model,
            slice: slice,
            motionPolicy: motionPolicy,
            shellSurface: { [weak self] widget in
                self?.shellSurfaceView(widget, key: ShellBarKey(monitor: monitorId, island: slice))
            },
            shaderBackground: { [weak self] in
                self?.shellHost?.barShaderView(key: ShellBarKey(monitor: monitorId, island: slice))
            }
        )
    }

    private func removeBarForMonitor(_ monitorId: Monitor.ID) {
        if let instance = barsByMonitor[monitorId] {
            instance.nativeBackdrop?.close()
            if menuMonitorId == monitorId { MenuAnywhereController.shared.cancelTracking() }
            dragController.cancel()
            closeShellSystemStats(on: monitorId)
            removeSecondaryPanel(from: instance)
            surfaceCoordinator.unregister(id: instance.surfaceId())
            instance.primary.panel.orderOut(nil)
            instance.primary.panel.close()
            barsByMonitor.removeValue(forKey: monitorId)
            shellHost?.removeSurfaces(for: monitorId)
        }
    }

    func cleanup(keepingShell: Bool = false) {
        overlayMonitor.stop()
        overlayWindows = [:]
        nativeMenuBarReveal.stop()
        monitorsYieldingToMenuBar = []
        nativeIslandMenuRevealDisplays = []
        nativeIslandMenuRevealMonitor = nil
        mouseMenuRevealMonitor = nil
        revealedMenuMonitors = []
        autoHideDelays.cancelAll()
        autoHideTargets = []
        handleAutoHideMouseMoved(at: .zero)
        notificationBadgeTargetsByMonitor.removeAll()
        hoverPreview?.dismiss()
        dragController.cancel()
        if menuMonitorId != nil { MenuAnywhereController.shared.cancelTracking() }
        menuPresenter.cancel()
        renamePanel?.dismiss()
        menuMonitorId = nil
        renameMonitorId = nil
        for monitorId in Array(barsByMonitor.keys) {
            removeBarForMonitor(monitorId)
        }
        controller?.mouseEventHandler.reconcileMouseMoveSubscription()
        updateWallpaperMonitoring()
        if !keepingShell {
            stopShellHost()
        }
        syncNotificationBadges()
        menuBarHold?.update(topBarMode: nil, configuredHiding: false)
    }

    private func updateBarFrameAndPosition(
        for monitor: Monitor,
        resolved: ResolvedBarSettings,
        snapshot: WorkspaceBarSnapshot,
        instance: WorkspaceBarInstance
    ) {
        let geometry = WorkspaceBarGeometry.resolve(monitor: monitor, resolved: resolved, isVisible: true)
        instance.model.position = WorkspaceBarGeometry.effectivePosition(for: monitor, resolved: resolved)
        if let split = instance.splitLayout(
            geometry: geometry,
            snapshot: snapshot,
            monitor: monitor,
            resolved: resolved
        ) {
            let zones = WorkspaceBarGeometry.nativeIslandGap(on: monitor, resolved: resolved) == nil
                ? nil : geometry.zones(frame: split.activeFrame, monitor: monitor, resolved: resolved)
            if instance.model.zones != zones {
                instance.model.zones = zones
            }
            applySplitLayout(split, resolved: resolved, instance: instance)
            if zones?.reservesDisplayCorners == true {
                if instance.nativeBackdrop == nil {
                    let backdrop = WorkspaceBarNativeBackdrop()
                    backdrop.overlayWindowNumber = overlayWindows[monitor.id]
                    instance.nativeBackdrop = backdrop
                }
                refreshNativeBackdrop(for: instance)
            } else {
                instance.nativeBackdrop?.close()
                instance.nativeBackdrop = nil
            }
        } else {
            instance.nativeBackdrop?.close()
            instance.nativeBackdrop = nil
            updateIslandView(instance.primary, model: instance.model, slice: .all, monitorId: instance.monitorId)
            removeSecondaryPanel(from: instance)
            let length = resolved.fullWidth ? 0 : instance.measuredLength(for: snapshot, slice: .all)
            var frame = geometry.frame(fittingLength: length, monitor: monitor, resolved: resolved)
            let backgroundExtension = instance.model.displayedFullscreenBackgroundExtension
            frame.origin.y -= backgroundExtension
            frame.size.height += backgroundExtension
            let zones = geometry.zones(frame: frame, monitor: monitor, resolved: resolved)
            if instance.model.zones != zones {
                instance.model.zones = zones
            }
            instance.primary.applyFrame(frame, using: frameApplier)
        }
        if !resolved.systemStatsButton {
            closeShellSystemStats(on: instance.monitorId)
        }
    }

    private func updateIslandView(
        _ island: WorkspaceBarIslandPanel,
        model: WorkspaceBarModel,
        slice: WorkspaceBarIslandSlice,
        monitorId: Monitor.ID
    ) {
        guard island.slice != slice, controller != nil else { return }
        shellHost?.removeSurfaces(for: monitorId, island: island.slice)
        island.slice = slice
        island.hostingView.rootView = makeBarView(model: model, slice: slice, monitorId: monitorId)
    }
}

extension WorkspaceBarManager {
    func topBarBottom(on monitorId: Monitor.ID) -> CGFloat? {
        guard let instance = barsByMonitor[monitorId], let controller, !instance.model.isRetracted else { return nil }
        let resolved = controller.workspaceBarPresentation(for: instance.monitor)
        guard controller.isWorkspaceBarEnabled(on: instance.monitor, resolved: resolved) else { return nil }
        switch WorkspaceBarGeometry.effectivePosition(for: instance.monitor, resolved: resolved) {
        case .overlappingMenuBar,
             .belowMenuBar:
            return [instance.primary.lastAppliedFrame, instance.secondary?.lastAppliedFrame]
                .compactMap { $0?.minY }.min()
        case .bottom,
             .left,
             .right:
            return nil
        }
    }

    func visibleBarFrames(on monitorId: Monitor.ID) -> [CGRect] {
        guard let instance = barsByMonitor[monitorId] else { return [] }
        return [instance.primary.panel, instance.secondary?.panel].compactMap { $0 }.filter(\.isVisible).map(\.frame)
    }

    func hiddenBarPanelPlacement(on monitorId: Monitor.ID) -> HiddenBarPanelPlacement? {
        guard let instance = barsByMonitor[monitorId], let attachment = popupAttachment(on: monitorId) else {
            return nil
        }
        let snapshot = instance.model.snapshot
        return HiddenBarPanelPlacement(
            attachment: attachment,
            visibleFrame: instance.monitor.visibleFrame,
            workspaceBar: HiddenBarPanelPlacement.WorkspaceBar(
                monitorId: monitorId,
                frame: instance.primary.panel.frame,
                backgroundStyle: snapshot.backgroundStyle,
                backgroundOpacity: snapshot.backgroundOpacity
            )
        )
    }

    func setHiddenBarJoin(_ join: HiddenBarPanelPlacement.Join?) {
        hiddenBarJoin = join
        for instance in barsByMonitor.values {
            let edge = hiddenBarJoinEdge(on: instance.monitor.id)
            if instance.model.hiddenBarJoinEdge != edge {
                instance.model.hiddenBarJoinEdge = edge
            }
        }
    }

    private func hiddenBarJoinEdge(on monitorId: Monitor.ID) -> PopupAttachment.Edge? {
        hiddenBarJoin?.monitorId == monitorId ? hiddenBarJoin?.edge : nil
    }

    func isWorkspaceBarWindow(_ window: NSWindow) -> Bool {
        barsByMonitor.values.contains {
            $0.primary.panel === window || $0.secondary?.panel === window
        }
    }

    func islandContexts(
        on monitorId: Monitor.ID
    ) -> [(instance: WorkspaceBarInstance, island: WorkspaceBarIslandPanel)] {
        guard let instance = barsByMonitor[monitorId] else { return [] }
        return [(instance, instance.primary)] + (instance.secondary.map { [(instance, $0)] } ?? [])
    }
}

extension WorkspaceBarManager {
    private func makeSecondaryPanel(
        for instance: WorkspaceBarInstance,
        resolved: ResolvedBarSettings
    ) -> WorkspaceBarIslandPanel? {
        guard controller != nil else { return nil }
        let island = WorkspaceBarIslandPanel(
            panel: makePanel(screen: screenProvider(instance.monitor.displayId)),
            rootView: makeBarView(model: instance.model, slice: .secondary, monitorId: instance.monitorId),
            resolved: resolved,
            monitor: instance.monitor
        )
        island.overlayWindowNumber = overlayWindows[instance.monitorId]
        surfaceCoordinator.register(
            window: island.panel,
            id: instance.secondarySurfaceId(),
            policy: WorkspaceBarInstance.surfacePolicy
        )
        return island
    }

    private func removeSecondaryPanel(from instance: WorkspaceBarInstance) {
        guard let secondary = instance.secondary else { return }
        dragController.cancel()
        shellHost?.removeSurfaces(for: instance.monitorId, island: .secondary)
        surfaceCoordinator.unregister(id: instance.secondarySurfaceId())
        secondary.panel.orderOut(nil)
        secondary.panel.close()
        instance.secondary = nil
    }

    private func applySplitLayout(
        _ split: WorkspaceBarSplitLayout,
        resolved: ResolvedBarSettings,
        instance: WorkspaceBarInstance
    ) {
        updateIslandView(instance.primary, model: instance.model, slice: .active, monitorId: instance.monitorId)
        instance.primary.applyFrame(split.activeFrame, using: frameApplier)
        if let secondaryFrame = split.secondaryFrame,
           let secondary = instance.secondary ?? makeSecondaryPanel(for: instance, resolved: resolved)
        {
            updateIslandView(secondary, model: instance.model, slice: .secondary, monitorId: instance.monitorId)
            secondary.applyFrame(secondaryFrame, using: frameApplier)
            instance.secondary = secondary
        } else {
            removeSecondaryPanel(from: instance)
        }
    }
}

extension WorkspaceBarManager {
    func popupAttachment(on monitorId: Monitor.ID) -> PopupAttachment? {
        guard let instance = barsByMonitor[monitorId], let controller,
              instance.primary.panel.isVisible, !instance.model.isRetracted else { return nil }
        return PopupAttachment(
            sourceFrame: instance.primary.panel.frame,
            edge: controller.workspaceBarPresentation(for: instance.monitor).position.popupEdge
        )
    }
}
