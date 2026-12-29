// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

struct WindowSwitcherItem {
    let handle: WindowHandle
    var title: String
    let appName: String
    let icon: NSImage?
    var workspaceName: String
    var isMinimized: Bool
    var monitorId: Monitor.ID? = nil
}

@MainActor
final class WindowSwitcherController {
    private weak var controller: WMController?
    private let panel: WindowSwitcherPanel
    private let stages: WindowSwitcherStages?
    private let makeStage: @MainActor (WMController) -> WindowSwitcherStage
    private var interactionMonitor: Monitor?
    private var hold: Task<Void, Never>?
    private var removalRefresh: Task<Void, Never>?
    private let capture: OverviewThumbnailCapture?
    private var previews = WindowSwitcherPreviews()
    private var previewHandles: [WindowHandle] = []
    private var isReconcilingPreviews = false
    private var items: [WindowSwitcherItem] = []
    private var selection = WindowSwitcherSelection()
    private var workspaceId: WorkspaceDescriptor.ID?
    private var visibleWorkspaceIds: Set<WorkspaceDescriptor.ID> = []
    private var scope = WindowSwitcherScope.allWorkspaces
    private var parallelGrids = false
    private var screenFrame = CGRect.zero
    private var scale: CGFloat = 2
    private let dismissalMonitor = PanelDismissalMonitor()
    private var generation: UInt64 = 0
    private let modifierFlags: () -> CGEventFlags
    private let armExternalSession: @MainActor (HotkeyCenter, CGEventFlags) -> UInt64?
    private let requestApplicationQuit: (pid_t) -> Bool
    private(set) var isVisible = false

    init(
        controller: WMController,
        previewCapture: OverviewThumbnailCapture? = nil,
        modifierFlags: @escaping () -> CGEventFlags = { CGEventSource.flagsState(.combinedSessionState) },
        armExternalSession: @escaping @MainActor (HotkeyCenter, CGEventFlags) -> UInt64? = {
            $0.beginExternalWindowSwitcherSession(holding: $1)
        },
        requestApplicationQuit: @escaping (pid_t) -> Bool = {
            NSRunningApplication(processIdentifier: $0)?.terminate() == true
        },
        makeStage: @escaping @MainActor (WMController) -> WindowSwitcherStage = { WindowSwitcherStage(controller: $0) }
    ) {
        self.controller = controller
        self.modifierFlags = modifierFlags
        self.armExternalSession = armExternalSession
        self.requestApplicationQuit = requestApplicationQuit
        self.makeStage = makeStage
        panel = WindowSwitcherPanel(ownedWindowRegistry: controller.ownedWindowRegistry)
        stages = previewCapture == nil && PreviewCaptureMode.current.usesRealWindows ? WindowSwitcherStages() : nil
        capture = stages == nil ? (previewCapture ?? OverviewThumbnailCapture(consumer: .windowSwitcher)) : nil
        capture?.onPreview = { [weak self] handle, frame in
            guard let self, isVisible else { return }
            panel.updatePreview(previews.preview(for: handle, candidate: frame), for: handle)
        }
        capture?.onReadinessChange = { [weak self] in
            self?.presentWhenReady()
        }
        panel.onSelect = { [weak self] token in
            self?.selection.select(token)
            self?.commit(focusOrigin: .pointerSelection)
        }
        panel.onCycleScope = { [weak self] in self?.handle(.cycleScope) }
        panel.onClose = { [weak self] token in self?.close(token) }
        panel.onVisibleItemsChanged = { [weak self] displayed in self?.captureVisibleItems(displayed) }
    }

    func handle(_ action: WindowSwitcherAction, generation: UInt64? = nil) {
        if case .begin = action {
            if isVisible { dismiss() }
            stages?.hide(commitPending: true)
            if let generation { self.generation = generation }
        } else if let generation, generation != self.generation {
            return
        }
        switch action {
        case let .begin(reverse, initialScope):
            begin(reverse: reverse, initialScope: initialScope)
        case let .cycle(reverse):
            cycle(reverse: reverse)
        case .cycleScope:
            guard isVisible else { return }
            scope = scope.next(offeringVisibleWorkspaces: visibleScopeAddsWorkspaces)
            controller?.settings.windowSwitcher.scope = scope
            reconcileItems()
            render()
        case let .moveRow(reverse):
            guard isVisible else { return }
            reconcileItems()
            if let stages {
                stages.moveRow(in: &selection, reverse: reverse)
            } else {
                selection.moveRow(columns: panel.columns, reverse: reverse)
            }
            render()
        case .close:
            if let token = selection.selected { close(token) }
        case .quit:
            quitSelectedApplication()
        case .commit:
            commit(focusOrigin: .keyboardOrProgrammatic)
        case .cancel:
            if isVisible { finish(animated: true) }
        }
    }

    func shutdown() {
        dismiss()
        capture?.releaseCache(reason: .shutdown)
        panel.close()
        stages?.close()
    }

    func dismiss() {
        finish(animated: false)
    }

    private func finish(animated: Bool, activate: @escaping () -> Void = {}) {
        hold?.cancel()
        hold = nil
        removalRefresh?.cancel()
        removalRefresh = nil
        if !animated {
            stages?.hide()
            dismissalMonitor.stop()
        }
        controller?.hotkeys.cancelWindowSwitcherSession(generation: generation)
        capture?.clear()
        if controller?.settings.windowSwitcher.enabled != true || controller?.isLockScreenActive == true {
            capture?.releaseCache()
        }
        items.removeAll()
        previews.removeAll()
        previewHandles.removeAll()
        selection = WindowSwitcherSelection()
        guard isVisible else { return }
        isVisible = false
        controller?.focusPolicyEngine.endLease(owner: .windowSwitcher)
        if let stages, animated {
            dismissalMonitor.updatePanels([])
            stages.exit { [weak self] restored in
                self?.dismissalMonitor.stop()
                if restored { activate() }
            }
        } else {
            dismissalMonitor.stop()
            if stages == nil { panel.hide() }
            activate()
        }
    }
}

extension WindowSwitcherController {
    private func begin(reverse: Bool, initialScope: WindowSwitcherScope?) {
        guard let controller, controller.settings.windowSwitcher.enabled,
              !controller.isLockScreenActive, !controller.isOverviewOpen(),
              !controller.commandPaletteController.isVisible,
              let monitor = controller.monitorForInteraction()
        else {
            dismiss()
            return
        }
        prepareSelection(reverse: reverse, initialScope: initialScope, controller: controller, monitor: monitor)
        show(controller: controller)
    }

    @discardableResult
    private func prepareSelection(
        reverse: Bool, initialScope: WindowSwitcherScope?, controller: WMController, monitor: Monitor
    ) -> WindowToken? {
        workspaceId = controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id
        visibleWorkspaceIds = controller.workspaceManager.visibleWorkspaceIds()
        scope = initialScope ?? controller.settings.windowSwitcher.scope
        parallelGrids = controller.settings.windowSwitcher.parallelGrids
        interactionMonitor = monitor
        screenFrame = monitor.visibleFrame
        scale = NSScreen.screens.first { $0.displayId == monitor.displayId }?.backingScaleFactor ?? 2
        let current = controller.focusedOrFrontmostWindowTokenForAutomation(
            preferFrontmostWhenExternalOrOwnedFocusActive: true
        ).map { listedToken($0, manager: controller.workspaceManager) }
        items = buildItems(controller: controller)
        selection.begin(
            tokens: scopedItems().map { $0.handle.id }, current: current, reverse: reverse,
            recent: listedRecency(manager: controller.workspaceManager)
        )
        return current
    }

    private func show(controller: WMController) {
        isVisible = true
        controller.focusPolicyEngine.beginLease(owner: .windowSwitcher, reason: "window_switcher", duration: nil)
        if stages != nil {
            // Give quick chords a focus-only path. Never order the shield or
            // submit transforms until the user actually holds the modifier.
            hold = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled, let self, isVisible else { return }
                // The user can reload the Dock helper after OmniWM has launched.
                self.controller?.axManager.nativeParks.activateIfAvailable()
                hold = nil
                render()
            }
        }
        dismissalMonitor.start(
            panels: stages == nil ? [panel] : [],
            isExemptWindow: { _ in false },
            onDismiss: { [weak self] in self?.dismiss() }
        )
        render()
    }

    private func buildItems(controller: WMController) -> [WindowSwitcherItem] {
        return controller.workspaceManager.allEntries().compactMap { entry -> WindowSwitcherItem? in
            guard !entry.observedState.isNativeWithdrawn || entry.observedState.isMinimized,
                  entry.target.hostedMetadata?.role.isSheet != true,
                  let handle = controller.workspaceManager.handle(for: entry.token),
                  let workspace = controller.workspaceManager.descriptor(for: entry.workspaceId)
            else { return nil }
            let presentation = controller.appInfoCache.presentation(
                for: entry, title: AXWindowService.titlePreferFast(windowId: UInt32(entry.windowId))
            )
            let title = presentation.title ?? ""
            return WindowSwitcherItem(
                handle: handle,
                title: title.isEmpty ? (presentation.name ?? "Window") : title,
                appName: presentation.name ?? "Unknown",
                icon: presentation.icon,
                workspaceName: controller.settings.workspaces.displayName(for: workspace.name),
                isMinimized: entry.observedState.isMinimized
            )
        }
    }

    private func scopedItems() -> [WindowSwitcherItem] {
        guard let controller else { return [] }
        let manager = controller.workspaceManager
        let byToken = Dictionary(uniqueKeysWithValues: items.map { ($0.handle.id, $0) })
        let scoped = manager.workspaces.filter { workspace in
            switch scope {
            case .allWorkspaces: true
            case .visibleWorkspaces: visibleWorkspaceIds.contains(workspace.id)
            case .activeWorkspace: workspace.id == workspaceId
            }
        }
        .flatMap { workspace in
            orderedEntries(in: workspace.id, manager: manager).compactMap { entry -> WindowSwitcherItem? in
                guard !entry.observedState.isNativeWithdrawn || entry.observedState.isMinimized,
                      var item = byToken[entry.token],
                      manager.handle(for: entry.token) === item.handle
                else { return nil }
                item.workspaceName = controller.settings.workspaces.displayName(for: workspace.name)
                item.isMinimized = entry.observedState.isMinimized
                if stages != nil, parallelGrids { item.monitorId = previewMonitor(for: entry, manager: manager) }
                if let metadata = entry.target.hostedMetadata {
                    item.title = metadata.title
                    if metadata.role == .main,
                       controller.shellAppWindowManager.activeSheet(for: entry.token) != nil
                    {
                        item.title += " — " + "Dialog open"
                    }
                }
                return item
            }
        }
        guard controller.settings.windowSwitcher.order == .lastUsed else { return scoped }
        return WindowSwitcherOrder.lastUsed.orderedItems(scoped, recent: listedRecency(manager: manager))
    }

    private func previewMonitor(for entry: WindowState, manager: WorkspaceManager) -> Monitor.ID? {
        let topology = manager.spaceTopology
        if topology.displays.count > 1, let space = topology.spaceForWindow(entry.windowId) {
            let displays = topology.displays.filter { $0.currentSpaceId == space || $0.spaceIds.contains(space) }
            if displays.count == 1, let display = displays.first,
               let monitor = manager.monitors.first(where: {
                   ($0.displayUUID ?? String($0.displayId)) == display.displayIdentifier
               })
            {
                return monitor.id
            }
        }
        if entry.mode == .floating, entry.hiddenState == nil, let id = entry.observedState.monitorId,
           manager.monitor(byId: id) != nil
        {
            return id
        }
        return manager.monitorId(for: entry.workspaceId)
    }

    private func listedToken(_ token: WindowToken, manager: WorkspaceManager) -> WindowToken {
        guard let role = manager.entry(for: token)?.target.hostedMetadata?.role, role.isSheet else { return token }
        return manager.hostedFamilyRoot(for: token) ?? token
    }

    private func listedRecency(manager: WorkspaceManager) -> [WindowToken] {
        var seen: Set<WindowToken> = []
        return manager.windowFocusRecencyOrder.map { listedToken($0, manager: manager) }
            .filter { seen.insert($0).inserted }
    }

    private func orderedEntries(in workspaceId: WorkspaceDescriptor.ID, manager: WorkspaceManager) -> [WindowState] {
        let entries = manager.entries(in: workspaceId)
        if manager.activeLayoutKind(for: workspaceId).usesGroupedTiles,
           let root = manager.dwindleEngine?.root(for: workspaceId)
        {
            let byToken = Dictionary(uniqueKeysWithValues: entries.map { ($0.token, $0) })
            var seen: Set<WindowToken> = []
            return (root.collectAllWindows() + entries.map(\.token)).compactMap { token in
                guard seen.insert(token).inserted else { return nil }
                return byToken[token]
            }
        }
        return WorkspaceEntryOrdering.orderedEntries(
            consume entries,
            topology: manager.layoutTopology(for: workspaceId)
        )
    }

    private func reconcileItems() {
        selection.reconcile(tokens: scopedItems().map { $0.handle.id })
    }

    @discardableResult
    private func cycle(reverse: Bool) -> ExternalCommandResult {
        guard isVisible else { return .noChange }
        let previous = selection.selected
        reconcileItems()
        if selection.selected == previous { selection.cycle(reverse: reverse) }
        render()
        guard selection.selected != nil else { return .notFound }
        return selection.selected == previous ? .noChange : .executed
    }

    private func render() {
        guard let controller else { return }
        let visibleItems = scopedItems()
        if let stages {
            guard hold == nil, let interactionMonitor else { return }
            stages.display(
                .init(items: visibleItems, selected: selection.selected, scope: scope,
                      hasCaptureAccess: false, showsFooter: controller.settings.windowSwitcher.showFooter),
                monitors: parallelGrids ? controller.workspaceManager.monitors : [interactionMonitor],
                interactionMonitor: interactionMonitor
            ) { id in
                configureStage(makeStage(controller), monitorId: id)
            }
            dismissalMonitor.updatePanels(stages.visiblePanels)
            return
        }
        let hasCaptureAccess = ScreenCapturePermissionMonitor.shared.isGranted
        panel.prepare(
            content: WindowSwitcherPanel.Content(
                items: visibleItems,
                selected: selection.selected,
                scope: scope,
                hasCaptureAccess: hasCaptureAccess,
                showsFooter: controller.settings.windowSwitcher.showFooter
            ),
            screenFrame: screenFrame
        )
    }

    private func configureStage(_ stage: WindowSwitcherStage, monitorId: Monitor.ID) -> WindowSwitcherStage {
        stage.onSelect = panel.onSelect
        stage.onClose = panel.onClose
        stage.onScope = panel.onCycleScope
        stage.onCancel = { [weak self] in self?.handle(.cancel) }
        stage.onPage = { [weak self] direction in
            guard let self, isVisible,
                  let token = stages?.pageSelection(on: monitorId, selected: selection.selected, direction: direction)
            else { return }
            selection.select(token)
            render()
        }
        return stage
    }

    private func captureVisibleItems(_ displayed: [WindowSwitcherItem]) {
        guard isVisible, let capture, let controller else { return }
        previewHandles = displayed.filter { !$0.isMinimized }.map(\.handle)
        isReconcilingPreviews = true
        defer {
            isReconcilingPreviews = false
            presentWhenReady()
        }
        guard ScreenCapturePermissionMonitor.shared.isGranted else {
            previews.removeAll()
            capture.clear()
            capture.releaseCache()
            return
        }
        for item in displayed {
            panel.updatePreview(
                previews.preview(for: item.handle, candidate: capture.preview(for: item.handle)),
                for: item.handle
            )
        }
        capture.reconcile(
            represented: Set(controller.workspaceManager.allEntries().compactMap {
                controller.workspaceManager.handle(for: $0.token)
            }),
            visible: displayed.filter { !$0.isMinimized }.map {
                OverviewPreviewRequest(handle: $0.handle, pixelWidth: Int(220 * scale), pixelHeight: Int(180 * scale))
            },
            prioritizing: displayed.first { $0.handle.id == selection.selected }?.handle,
            firstFrameOnly: true
        )
    }

    private func presentWhenReady() {
        guard let capture, isVisible, !isReconcilingPreviews else { return }
        let pending = capture.hasPendingFirstFrames
        panel.setCapturePending(pending)
        guard previews.isReady(for: previewHandles) || !pending else { return }
        panel.present()
    }

    func refreshWindows() {
        guard isVisible else { return }
        reconcileItems()
        render()
    }

    func layoutWillChange(_ plan: WorkspaceLayoutPlan) {
        guard plan.isActiveWorkspace else { return }
        stages?.layoutWillChange(plan.diff.frameChanges, resumePreviews: isVisible)
    }

    func windowRemoved(_ token: WindowToken) {
        guard isVisible, removalRefresh == nil, items.contains(where: { $0.handle.id == token }) else { return }
        // An app can remove several windows in one turn without changing managed focus.
        removalRefresh = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self else { return }
            removalRefresh = nil
            refreshWindows()
        }
    }

    private func close(_ token: WindowToken) {
        guard isVisible, let controller,
              let target = scopedItems().first(where: { $0.handle.id == token })
        else { return }
        selection.select(token)
        render()
        if !controller.windowActionHandler.closeWindow(handle: target.handle) { NSSound.beep() }
    }

    private func quitSelectedApplication() {
        guard isVisible, let controller, let token = selection.selected,
              scopedItems().contains(where: { $0.handle.id == token }) else { return }
        if let root = controller.workspaceManager.hostedFamilyRoot(for: token) {
            // Closing the root shuts down the hosted app without quitting OmniWM.
            if !controller.shellAppWindowManager.close(root) { NSSound.beep() }
        } else if token.pid == getpid() || !requestApplicationQuit(token.pid) {
            NSSound.beep()
        }
    }

    private func commit(focusOrigin: ManagedFocusOrigin) {
        guard isVisible else { return }
        let target = selectedHandle()
        finish(animated: true) { [weak self] in
            guard let self, let target, let controller, !controller.isLockScreenActive,
                  controller.workspaceManager.handle(for: target.id) === target else { return }
            activate(target, focusOrigin: focusOrigin)
        }
    }

    private func selectedHandle() -> WindowHandle? {
        scopedItems().first { $0.handle.id == selection.selected }?.handle
    }

    @discardableResult
    private func activate(_ target: WindowHandle, focusOrigin: ManagedFocusOrigin) -> ExternalCommandResult {
        guard let controller else { return .ignoredDisabled }
        if controller.windowActionHandler
            .focusWindowFromBar(handle: target, focusOrigin: focusOrigin) { return .executed }
        NSSound.beep()
        return .windowActionFailed
    }

    private var visibleScopeAddsWorkspaces: Bool {
        if let workspaceId, visibleWorkspaceIds.contains(workspaceId) {
            return visibleWorkspaceIds.count > 1
        }
        return !visibleWorkspaceIds.isEmpty
    }

    func advanceFromAutomation(reverse: Bool, scope: WindowSwitcherScope?) -> ExternalCommandResult {
        guard let controller, controller.settings.windowSwitcher.enabled, !controller.isLockScreenActive
        else { return .ignoredDisabled }
        guard !controller.commandPaletteController.isVisible else { return .noChange }
        if isVisible { return cycle(reverse: reverse) }
        guard let monitor = controller.monitorForInteraction() else { return .notFound }

        let held = modifierFlags().intersection(WindowSwitcherInput.releaseModifiers)
        let current = prepareSelection(reverse: reverse, initialScope: scope, controller: controller, monitor: monitor)
        if !held.isEmpty, modifierFlags().contains(held),
           let sessionGeneration = armExternalSession(controller.hotkeys, held)
        {
            generation = sessionGeneration
            if modifierFlags().contains(held) {
                show(controller: controller)
                return .executed
            }
        }

        let target = selectedHandle()
        dismiss()
        guard let target else { return .notFound }
        if target.id == current, controller.workspaceManager.nativeManagedFocusToken == target.id,
           controller.workspaceManager.pendingFocusedToken == nil
        {
            return .noChange
        }
        return activate(target, focusOrigin: .keyboardOrProgrammatic)
    }
}
