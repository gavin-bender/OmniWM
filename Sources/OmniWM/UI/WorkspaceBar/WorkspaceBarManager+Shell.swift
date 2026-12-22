// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import OmniWMIPC

extension WorkspaceBarManager {
    func hasShellIsland(on monitor: Monitor) -> Bool {
        shellHost?.config.island?.includes(monitor) == true
    }

    func prepareShell(for bars: [DesiredBarSurface], settings: SettingsStore) {
        lastBars = bars
        if (controller?.workspaceBarRefreshIsEnabled ?? settings.workspaceBar.enabled)
            || (controller?.isOmniWMIslandEnabled ?? settings.island.enabled)
        {
            startShellHostIfNeeded(settings: settings)
        } else {
            if shellHost != nil { stopShellHost() }
        }
        shellHost?.updateWorld()
        shellHost?.updateBars()
    }

    func applyIslands(_ islands: [DesiredIslandSurface]) {
        guard let controller else { return }
        lastIslands = controller.isOmniWMIslandEnabled ? islands.filter { island in
            let resolved = controller.workspaceBarPresentation(for: island.monitor)
            return !controller.isWorkspaceBarEnabled(on: island.monitor, resolved: resolved)
                || WorkspaceBarGeometry.nativeIslandGap(on: island.monitor, resolved: resolved) == nil
        } : []
        shellHost?.systemOverlays = systemOverlays
        shellHost?.updateIslands(lastIslands, level: WorkspaceBarIslandPanel.islandLevel)
        updateOverlayMonitoring()
    }

    func shellSnapshot(for bar: DesiredBarSurface) -> WorkspaceBarSnapshot {
        var snapshot = bar.snapshot.replacingShellWidgets(shellHost?.slots(for: bar.monitor.id) ?? [])
        snapshot.barShader = shellHost?.config.barShader
        if snapshot.baseBackgroundStyle == .transparent, let shellHost, shellHost.config.desktopThemeName != nil {
            snapshot.barContrast = shellHost.resources.transparentBarPalette.barContrast
        }
        return snapshot
    }

    private func applyShellProfile(_ config: ShellConfig) {
        guard let controller else { return }
        let bar = config.barOverride
        if controller.settings.workspaceBar.profileOverride != bar {
            controller.settings.workspaceBar.profileOverride = bar
            controller.updateWorkspaceBarSettings()
        }
        if controller.settings.hiddenBar.profileOverride != config.hiddenBarOverride {
            controller.settings.hiddenBar.profileOverride = config.hiddenBarOverride
            controller.updateHiddenBarSettings()
        }
    }

    func shellConfigurationSaved(_ config: ShellConfig) {
        guard !shellConfiguration.packageAdmissionHeld else { return }
        controller?.desktopThemes.configurationChanged(config)
        if let shellHost {
            shellHost.applyConfig(config, problems: shellConfiguration.configProblems)
        } else {
            applyShellProfile(config)
            commandPaletteConfigCache = nil
            updateShellTheme(config, needed: usesShellThemeWithoutHost)
            controller?.appThemeShellIsOff(
                theme: { [weak self] in self?.appThemeFallbackTheme() ?? .native },
                refresh: true
            )
        }
        if shellHost != nil || commandPaletteResources != nil {
            controller?.commandPaletteController.prewarmShell(from: self)
        }
    }

    func toggleShellSystemStats(preferring monitors: [Monitor]) -> Bool {
        guard let host = shellHost, let widget = host.systemStatsWidget else { return false }
        if host.popout?.widget == widget {
            host.closePopout()
            return true
        }
        let headless = host.config.barLane(of: widget) == nil ? monitors.first : nil
        guard let monitor = monitors.first(where: { host.shows(widget, on: $0.id) }) ?? headless else { return false }
        return host.togglePopout(of: widget, on: monitor.id)
    }

    func closeShellSystemStats(on monitorId: Monitor.ID) {
        guard let host = shellHost, let popout = host.popout, popout.widget == host.systemStatsWidget,
              popout.key.monitor == monitorId
        else {
            return
        }
        host.closePopout()
    }

    func stopShellHost() {
        controller?.settings.workspaceBar.profileOverride = nil
        controller?.settings.hiddenBar.profileOverride = nil
        let host = shellHost
        shellHost = nil
        browserFavicons.synchronize([:])
        lastBars = []
        lastIslands = []
        notificationBadges.onLabelsChange = nil
        host?.stop()
        if let host {
            updateShellTheme(host.config, needed: usesShellThemeWithoutHost)
        }
        controller?.appThemeShellIsOff { [weak self] in self?.appThemeFallbackTheme() ?? .native }
        setShellBadgeDemand(false)
        stopStatusItems()
        controller?.mouseEventHandler.reconcileMouseMoveSubscription()
    }

    func flushShellForQuit() async {
        isQuittingShell = true
        shellConfiguration.stopObserving(for: .shellTheme)
        stopWallpaperPalette()
        shellHost?.stop()
        await shellConfiguration.flush()
        await ShellWidgetHost.flushRetiredWork()
    }

    func toggleShell(_ name: String) -> Bool {
        let monitor = controller?.workspaceManager.interactionMonitorId ?? lastBars.first?.monitor.id
        return monitor.flatMap { shellHost?.toggle(name, on: $0) } == true
    }

    var needsShellEdgeMouseMoves: Bool {
        shellHost?.drawers.contains { $0.hover || $0.closesOnLeave } == true
    }

    func handleShellEdgeHover(at pointer: CGPoint) {
        guard needsShellEdgeMouseMoves, let host = shellHost, let controller else { return }
        switch shellEdgeHover.update(
            pointer: pointer,
            drawers: host.drawers,
            monitors: controller.workspaceManager.monitors,
            buttonsDown: NSEvent.pressedMouseButtons != 0,
            open: host.openDrawer,
            islandDragging: host.islandDragging
        ) {
        case let .open(drawer, monitor)?: _ = host.toggleDrawer(drawer, on: monitor)
        case .close?: host.closeDrawer()
        case nil: break
        }
    }

    func startShellHostIfNeeded(settings: SettingsStore) {
        guard shellHost == nil else { return }
        let configDirectory = settings.settingsFileURL.deletingLastPathComponent()
        let backups = ShellDefaults.sync(into: ShellWidgetHost.shellDirectory(in: configDirectory))
        if !backups.isEmpty {
            Self.presentReplacedShellDefaults(backups)
        }
        let host = makeShellHost(configDirectory: configDirectory)
        observeShellHost(host)
        shellHost = host
        host.onSourceFilesChanged = { [weak self, weak settings] in
            guard let settings else { return }
            self?.refreshShellPermissionStyleReceipts(settings.shellPermissions)
        }
        host.onBadgesDemandChange = { [weak self] in self?.setShellBadgeDemand($0) }
        host.onBadgeRefresh = { [weak self] in self?.notificationBadges.readNow() }
        configureStatusItemBridge(for: host)
        host.onBarWindowLayoutDemandChange = { [weak self] demanded in
            guard let controller = self?.controller else { return }
            controller.barWindowLayoutDemanded = demanded
            controller.surfaceReconciler.noteBordersAndBarsChanged()
        }
        host.onVisibleContainersDemandChange = { [weak self] demanded in
            guard let controller = self?.controller else { return }
            controller.visibleContainersDemanded = demanded
            controller.surfaceReconciler.noteBordersAndBarsChanged()
        }
        notificationBadges.onLabelsChange = { [weak self] in
            guard let self else { return }
            if notificationBadges.mode != .off { shellHost?.updateBars() }
            publishShellBadges()
        }
        host.onFlexCommand = { [weak self] name in
            self?.controller?.enqueueWidgetFlexCommand(name) ?? .unavailable
        }
        host.setBarColors(accent: settings.workspaceBar.accentColor, foreground: settings.workspaceBar.textColor)
        host.onPaletteChange = { [weak self] theme in
            self?.controller?.appThemePaletteDidChange(theme)
        }
        host.desktopPrompts = shellPermissionPrompts
        shellPermissionPrompts?.observe(host)
        setShellLocked(controller?.isLockScreenActive == true)
        host.setDisplaysAsleep(controller?.displaysAsleep == true)
        host.start()
        controller?.commandPaletteController.prewarmShell(from: self)
    }

    private func makeShellHost(configDirectory: URL) -> ShellWidgetHost {
        ShellWidgetHost(
            configDirectory: configDirectory,
            configurationCoordinator: shellConfiguration,
            resources: makeShellResources(),
            desktopPresentations: shellDesktopPresentations,
            focusPolicyEngine: controller?.focusPolicyEngine,
            sessionToken: shellSessionToken,
            permissions: shellPermissions,
            allowsIsland: controller?.usesBeaconIsland != true,
            world: { [weak self] in
                self?.controller?.shellWorld() ?? ShellWorldData()
            },
            vars: { [weak self] in
                self?.shellVars ?? [:]
            },
            bars: { [weak self] in
                self?.shellBars() ?? [:]
            },
            onLayoutChange: { [weak self] in
                self?.apply(self?.lastBars ?? [])
            },
            onCommand: { [weak self] request, origin in
                self?.performShellRequest(request, origin: origin)
            },
            onMenu: { [weak self] request in
                self?.showShellMenu(request)
            },
            onPreview: { [weak self] request in
                self?.shellPreviewChanged(request)
            },
            onDrag: { [weak self] request in
                self?.shellDragChanged(request)
            },
            onPopoutChange: { [weak self] in
                self?.updateOpenWidgetBar()
            },
            onTitleDemandChange: { demands in
                AppAXContextRegistry.setWindowTitleNotifications(demands)
            }
        )
    }

    func makeShellResources() -> ShellResources {
        ShellResources(
            motion: motionPolicy,
            appVolumes: controller?.appVolumeMixer,
            media: controller?.mediaController,
            calendar: controller?.calendarController,
            notifications: ShellNotificationsController(menuBarAccess: { [weak self] active in
                self?.menuBarHold?.setMenuAccess(active, for: .notifications) ?? false
            }),
            windowIcon: { [weak self] id in self?.browserFavicons.images[id] ?? self?.shellItemIcons[id] },
            iconOverride: { [weak self] bundleId in
                self?.controller?.workspaceBarIconResolver.image(for: bundleId)
            },
            keepAwake: { [weak self] command in self?.controller?.performKeepAwake(command) }
        )
    }

    private func observeShellHost(_ host: ShellWidgetHost) {
        host.onToggleNamesChange = { [weak self] in
            self?.controller?.settings.reconcileDynamicHotkeys()
        }
        host.onWidgetsChange = { [weak self] in
            NotificationCenter.default.post(name: .shellWidgetsDidChange, object: nil)
            guard let bridge = self?.controller?.ipcApplicationBridge else { return }
            Task {
                await bridge.publishEvent(.shellWidgets)
            }
        }
        host.onWidgetSettings = { [weak self] name, destination in
            guard let controller = self?.controller else { return }
            switch destination {
            case .widget:
                SettingsWindowController.shared.show(
                    settings: controller.settings,
                    controller: controller,
                    section: .styles,
                    itemID: name
                )
            case .permissions:
                controller.statusBarController?.openSettings(
                    section: .network,
                    anchor: NetworkPermissionsPage.anchor(.bar, name)
                )
            case .applications:
                NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
            }
        }
        host.onWidgetMenu = { [weak self] request in
            self?.showWidgetMenu(request)
        }
        host.onConfigChange = { [weak self] config in
            self?.shellConfiguration.adopt(config)
            self?.controller?.desktopThemes.configurationChanged(config)
            self?.statusItemBridge?.updateTargets(from: config)
            self?.updateShellTheme(config)
            NotificationCenter.default.post(name: .shellConfigDidChange, object: nil)
            self?.applyShellProfile(config)
            self?.applyIslands(self?.lastIslands ?? [])
            if self?.controller?.isOmniWMIslandEnabled == true {
                self?.controller?.surfaceReconciler.noteWorldChanged()
            }
            self?.controller?.mouseEventHandler.reconcileMouseMoveSubscription()
            self?.controller?.commandPaletteController.prewarmShell(from: self)
        }
    }

    func updateShellPermissions(_ settings: SettingsStore, reloadingManagedPolicy: Bool = false) {
        guard shellPermissions.update(
            decisions: settings.shellPermissions.effectiveDecisions,
            managed: reloadingManagedPolicy ? ShellManagedPolicy.current() : nil
        ) else { return }
        refreshShellPermissionConsumers()
    }

    func shellPermissionTitle(of principal: ShellWidgetPrincipal) -> String? {
        controller?.shellAppWindowManager.permissionTitle(of: principal) ?? shellHost?.title(of: principal)
    }

    func setShellLocked(_ locked: Bool) {
        shellHost?.setLocked(locked)
        shellPermissionPrompts?.setSuspended(locked)
    }

    private func keepsShellInstance(_ bar: DesiredBarSurface) -> Bool {
        guard !bar.isRetained else { return true }
        guard let controller else { return false }
        return controller.isWorkspaceBarEnabled(
            on: bar.monitor,
            resolved: controller.settings.workspaceBar.resolved(for: bar.monitor)
        )
    }

    private func shellBars() -> [ShellBarKey: ShellBarData] {
        var result: [ShellBarKey: ShellBarData] = [:]
        var icons: [String: NSImage] = [:]
        var browsers: [String: WorkspaceBarBrowserFavicons.Window] = [:]
        shellCompactedScratchpads = [:]
        guard let controller else { return result }
        let settings = controller.settings.workspaceBar
        let showsLayout = controller.settings.statusBar.showLayout
        for bar in lastBars where keepsShellInstance(bar) {
            let resolved = controller.workspaceBarPresentation(for: bar.monitor)
            let projection = bar.snapshot.projection
            for item in projection.items.flatMap(\.windows) + projection.scratchpads.flatMap(\.windows) {
                guard let bundle = item.bundleId, WorkspaceBarBrowserFavicons.supports(bundle),
                      controller.workspaceBarIconResolver.image(for: bundle) == nil,
                      let window = item.allWindows.first(where: \.isFocused) ?? item.allWindows.first,
                      let reference = controller.workspaceManager.entry(for: window.id)?.axRef
                else { continue }
                let id = ShellBarData.id(item.id, shellSessionToken)
                browsers[id] = .init(reference: reference, title: window.title)
            }
            var style = ShellBarStyle(
                resolved, settings: settings, snapshot: bar.snapshot, menuBarHidden: menuBarHiddenByShellBars
            )
            style.dark = usesDarkPalette(resolved, on: bar.monitor)
            var data = ShellBarData(
                monitor: bar.monitor,
                snapshot: bar.snapshot,
                style: style,
                sessionToken: shellSessionToken,
                badges: notificationBadges,
                icons: &icons
            )
            data.drag = ShellBarDrag(shellDrag, snapshot: bar.snapshot, sessionToken: shellSessionToken)
            if showsLayout, let workspaceId = controller.workspaceManager.visibleWorkspaceId(on: bar.monitor.id) {
                data.layout = controller.workspaceManager.activeLayoutKind(for: workspaceId)
            }
            if controller.visibleContainersDemanded {
                data.visibleContainers = controller.settings.niri.visibleContainerCountUntracked(for: bar.monitor)
            }
            let geometry = WorkspaceBarGeometry.resolve(monitor: bar.monitor, resolved: resolved, isVisible: true)
            let islands: [WorkspaceBarIslandSlice] = WorkspaceBarInstance.splits(
                bar.snapshot,
                geometry: geometry,
                monitor: bar.monitor,
                resolved: resolved
            ) ? [.active, .secondary] : [.all]
            for island in islands {
                data.island = island
                if island != .active {
                    compactScratchpads(in: &data, slice: island, bar: bar, geometry: geometry, resolved: resolved)
                }
                data.workspacesRoom = island == .all
                    ? workspacesRoom(for: bar, geometry: geometry, resolved: resolved)
                    : nil
                result[ShellBarKey(monitor: bar.monitor.id, island: island)] = data
            }
        }
        shellItemIcons = icons
        browserFavicons.synchronize(browsers)
        return result
    }

    private func compactScratchpads(
        in data: inout ShellBarData,
        slice: WorkspaceBarIslandSlice,
        bar: DesiredBarSurface,
        geometry: WorkspaceBarGeometry,
        resolved: ResolvedBarSettings
    ) {
        guard !data.scratchpads.isEmpty, !bar.snapshot.orientation.isVertical, let shellHost else { return }
        let compact = Self.compactScratchpads(
            bar.snapshot,
            beside: shellHost.slots(for: bar.monitor.id).filter { $0.island == slice },
            availableWidth: WorkspaceBarInstance.scratchpadWidth(
                on: slice,
                geometry: geometry,
                monitor: bar.monitor,
                resolved: resolved
            ),
            icons: shellHost.config.scratchpadIcons
        )
        for index in data.scratchpads.indices {
            data.scratchpads[index].compact = compact.contains(data.scratchpads[index].id)
        }
        shellCompactedScratchpads[bar.monitor.id] = compact
    }

    private func workspacesRoom(
        for bar: DesiredBarSurface,
        geometry: WorkspaceBarGeometry,
        resolved: ResolvedBarSettings
    ) -> Double? {
        guard !bar.snapshot.orientation.isVertical, let shellHost else { return nil }
        let frame = geometry.frame(fittingLength: 0, monitor: bar.monitor, resolved: resolved)
        guard let zones = geometry.zones(frame: frame, monitor: bar.monitor, resolved: resolved) else { return nil }
        let compact = shellCompactedScratchpads[bar.monitor.id]
        return Self.workspacesRoom(
            beside: shellHost.slots(for: bar.monitor.id).filter { $0.island == .all },
            length: frame.width,
            zones: zones,
            scratchpads: compact.map { compact in
                WorkspaceBarScratchpadLayout.estimatedWidth(
                    of: bar.snapshot.scratchpads.map {
                        $0.presented(as: compact.contains($0.index) ? .compact : .expanded)
                    },
                    barHeight: bar.snapshot.barHeight,
                    icons: shellHost.config.scratchpadIcons
                )
            }
        )
    }

    enum ShellBarClick: Equatable {
        case focusWindow(WindowToken)
        case focusWorkspace(rawName: String)
        case toggleScratchpad(ScratchpadIndex)
    }
}

extension WorkspaceBarManager {
    func appTheme() -> ShellTheme {
        guard let shellHost else { return appThemeFallbackTheme() }
        return ShellWidgetHost.paletteTheme(
            config: shellHost.config,
            accent: shellHost.barColors.accent,
            foreground: shellHost.barColors.foreground
        )
    }

    func offerAppTheme(to service: AppThemeService) {
        if shellHost != nil {
            service.setTheme(appTheme())
        } else {
            updateShellTheme(commandPaletteConfig)
            service.setFallbackTheme { [weak self] in self?.appThemeFallbackTheme() ?? .native }
        }
    }

    func stopShellThemeObservationIfUnused() {
        guard shellHost == nil, !usesShellThemeWithoutHost else { return }
        shellConfiguration.stopObserving(for: .shellTheme)
        stopWallpaperPalette()
    }

    func appThemeFallbackTheme() -> ShellTheme {
        ShellWidgetHost.paletteTheme(
            config: commandPaletteConfig,
            accent: controller?.settings.workspaceBar.accentColor,
            foreground: controller?.settings.workspaceBar.textColor
        )
    }

    func updateShellTheme(_ config: ShellConfig, needed: Bool = true) {
        guard !isQuittingShell else { return }
        if needed, shellHost == nil {
            shellConfiguration.startObserving(for: .shellTheme)
        } else {
            shellConfiguration.stopObserving(for: .shellTheme)
        }
        guard needed, config.themeName == ShellWallpaperPalette.themeName else {
            stopWallpaperPalette()
            return
        }
        if let wallpaperPalette {
            wallpaperPalette.setScheme(config.wallpaperScheme)
            return
        }
        let destination = shellConfiguration.shellDirectory
            .appendingPathComponent("themes/\(ShellWallpaperPalette.themeName).luau")
        let writer = makeWallpaperPalette(destination, config.wallpaperScheme) { [weak self] problem in
            guard let self else { return }
            if let shellHost {
                guard !shellHost.configProblems.contains(problem) else { return }
                ShellConfig.report(problem, &shellHost.configProblems)
                shellHost.publishToggleNames()
            } else {
                Log.shell.error(problem)
            }
        }
        writer.onWrite = { [weak self] in
            guard let self else { return }
            if let shellHost {
                shellHost.reloadConfig()
            } else {
                shellConfiguration.requestRefresh()
            }
        }
        wallpaperPalette = writer
        writer.start()
    }

    private var usesShellThemeWithoutHost: Bool {
        commandPaletteResources != nil || controller?.appThemeService != nil
    }

    private func stopWallpaperPalette() {
        wallpaperPalette?.onWrite = nil
        wallpaperPalette?.stop()
        wallpaperPalette = nil
    }
}
