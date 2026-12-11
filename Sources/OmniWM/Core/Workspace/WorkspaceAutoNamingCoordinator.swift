// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

@MainActor
final class WorkspaceAutoNamingCoordinator {
    typealias NameGenerator = @MainActor (WorkspaceContentSnapshot) async -> String?

    private struct Request: Equatable {
        let workspaceId: WorkspaceDescriptor.ID
        let snapshot: WorkspaceContentSnapshot
        let manualName: String?
    }

    private struct Evaluation {
        let id: UUID
        let request: Request
        let task: Task<Void, Never>
    }

    private weak var controller: WMController?
    private let isModelAvailable: @MainActor () -> Bool
    private let generateName: NameGenerator
    private let debounceDuration: Duration

    private var pending: [String: Evaluation] = [:]
    private var lastEvaluated: [String: Request] = [:]

    init(
        controller: WMController,
        isModelAvailable: @escaping @MainActor () -> Bool = { WorkspaceAutoNamer.isIntelligenceAvailable },
        generateName: @escaping NameGenerator = WorkspaceAutoNamer.generateName,
        debounceDuration: Duration = .seconds(1.2)
    ) {
        self.controller = controller
        self.isModelAvailable = isModelAvailable
        self.generateName = generateName
        self.debounceDuration = debounceDuration
    }

    var canGenerateNames: Bool {
        guard let controller else { return false }
        return controller.settings.workspaces.autoNameWorkspaces
            && controller.isEnabled
            && controller.hasStartedServices
            && !controller.isLockScreenActive
            && isModelAvailable()
    }

    func applySettings() {
        guard let controller else { return }
        if controller.settings.workspaces.autoNameWorkspaces {
            refreshAll(immediate: true)
        } else {
            reset()
        }
    }

    func refreshAll(immediate: Bool = false) {
        guard let controller, canGenerateNames else {
            suspend()
            return
        }

        let workspaces = controller.workspaceManager.workspaces
        let workspaceNames = Set(workspaces.map(\.name))
        let previousNames = Set(pending.keys)
            .union(lastEvaluated.keys)
            .union(controller.settings.workspaces.automaticNames.keys)
        for name in previousNames.subtracting(workspaceNames) {
            discardName(for: name, controller: controller)
        }

        for workspace in workspaces {
            refresh(workspace, controller: controller, immediate: immediate)
        }
    }

    func workspaceChanged(_ workspaceId: WorkspaceDescriptor.ID?) {
        guard let workspaceId else {
            refreshAll()
            return
        }
        guard let controller, canGenerateNames,
              let workspace = controller.workspaceManager.descriptor(for: workspaceId)
        else { return }
        refresh(workspace, controller: controller, immediate: false)
    }

    func windowTitleChanged(windowId: UInt32, title: String?) {
        guard let controller, canGenerateNames,
              let entry = controller.workspaceManager.entry(forWindowId: Int(windowId)),
              let workspace = controller.workspaceManager.descriptor(for: entry.workspaceId)
        else { return }
        if let title {
            AXWindowService.cacheObservedTitle(title, windowId: windowId)
        }
        refresh(workspace, controller: controller, immediate: false)
    }

    func manualNameChanged(for name: String) {
        guard let controller else { return }
        discardName(for: name, controller: controller)
        guard canGenerateNames,
              let workspaceId = controller.workspaceManager.workspaceId(for: name, createIfMissing: false),
              let workspace = controller.workspaceManager.descriptor(for: workspaceId)
        else { return }
        refresh(workspace, controller: controller, immediate: true)
    }

    @discardableResult
    func requestReplacement(for workspace: WorkspaceDescriptor, manualName: String) -> Bool {
        guard let controller, canGenerateNames,
              controller.settings.workspaces.manualDisplayName(for: workspace.name) == manualName,
              let snapshot = snapshot(for: workspace, controller: controller)
        else { return false }
        let request = Request(workspaceId: workspace.id, snapshot: snapshot, manualName: manualName)
        schedule(request, immediate: true)
        return true
    }

    func suspend() {
        for evaluation in pending.values {
            evaluation.task.cancel()
        }
        pending.removeAll()
    }

    func reset() {
        suspend()
        lastEvaluated.removeAll()
        guard let controller, !controller.settings.workspaces.automaticNames.isEmpty else { return }
        let names = Array(controller.settings.workspaces.automaticNames.keys)
        controller.settings.workspaces.automaticNames.removeAll()
        refreshPresentation(for: names, controller: controller)
    }

    private func refresh(_ workspace: WorkspaceDescriptor, controller: WMController, immediate: Bool) {
        let name = workspace.name
        if let previous = lastEvaluated[name], previous.workspaceId != workspace.id {
            discardName(for: name, controller: controller)
        }
        let manualName = controller.settings.workspaces.manualDisplayName(for: name)
        if let manualName, pending[name]?.request.manualName != manualName {
            discardName(for: name, controller: controller)
            return
        }
        guard let snapshot = snapshot(for: workspace, controller: controller) else {
            discardName(for: name, controller: controller)
            return
        }

        let request = Request(workspaceId: workspace.id, snapshot: snapshot, manualName: manualName)
        guard pending[name]?.request != request else { return }
        if lastEvaluated[name] == request {
            pending.removeValue(forKey: name)?.task.cancel()
        } else {
            schedule(request, immediate: immediate)
        }
    }

    private func schedule(_ request: Request, immediate: Bool) {
        let name = request.snapshot.workspaceRawName
        pending[name]?.task.cancel()
        let id = UUID()
        let debounceDuration = self.debounceDuration
        let task = Task { [weak self] in
            if !immediate {
                do {
                    try await Task.sleep(for: debounceDuration)
                } catch {
                    return
                }
            }
            await self?.evaluate(request, id: id)
        }
        pending[name] = Evaluation(id: id, request: request, task: task)
    }

    private func evaluate(_ request: Request, id: UUID) async {
        let name = request.snapshot.workspaceRawName
        defer {
            if pending[name]?.id == id {
                pending.removeValue(forKey: name)
            }
        }
        guard let controller, requestIsCurrent(request, id: id, controller: controller) else { return }
        let generated = await generateName(request.snapshot)
        guard requestIsCurrent(request, id: id, controller: controller),
              let workspace = controller.workspaceManager.descriptor(for: request.workspaceId),
              snapshot(for: workspace, controller: controller) == request.snapshot
        else { return }

        if request.manualName == nil {
            lastEvaluated[name] = request
        }
        guard let generated,
              let label = WorkspaceAutoNamer.sanitizeGeneratedName(generated, workspaceRawName: name)
        else { return }

        let settings = controller.settings.workspaces
        if request.manualName != nil {
            var configs = settings.configurations
            guard let index = configs.firstIndex(where: { $0.name == name }) else { return }
            configs[index].displayName = nil
            settings.configurations = configs
            lastEvaluated[name] = Request(workspaceId: request.workspaceId, snapshot: request.snapshot, manualName: nil)
        }
        if settings.automaticNames[name] != label || request.manualName != nil {
            settings.automaticNames[name] = label
            refreshPresentation(for: [name], controller: controller)
        }
    }

    private func requestIsCurrent(_ request: Request, id: UUID, controller: WMController) -> Bool {
        let name = request.snapshot.workspaceRawName
        return !Task.isCancelled && pending[name]?.id == id && canGenerateNames
            && controller.settings.workspaces.manualDisplayName(for: name) == request.manualName
            && controller.workspaceManager.workspaceId(for: name, createIfMissing: false) == request.workspaceId
    }

    private func snapshot(for workspace: WorkspaceDescriptor, controller: WMController) -> WorkspaceContentSnapshot? {
        let manager = controller.workspaceManager
        let entries = manager.barVisibleEntries(in: workspace.id, showFloatingWindows: true)
        let selected = manager.selectedManagedToken
        let preferred = selected.flatMap { token in
            manager.workspace(for: token) == workspace.id ? token : nil
        } ?? manager.lastFocusedToken(in: workspace.id)
        let prioritized = entries.sorted { $0.token == preferred && $1.token != preferred }
        let windows = prioritized.prefix(6).map { entry in
            let hostedTitle = entry.target.hostedMetadata?.title
            return WorkspaceWindowContent(
                appName: hostedTitle ?? controller.appInfoCache.name(for: entry.pid) ?? String(localized: "App"),
                title: hostedTitle ?? AXWindowService.cachedTitle(windowId: UInt32(entry.windowId))
                    ?? entry.managedReplacementMetadata?.title,
                isFocused: entry.token == preferred
            )
        }
        guard !windows.isEmpty else { return nil }
        return WorkspaceContentSnapshot(workspaceRawName: workspace.name, windows: windows)
    }

    private func discardName(for name: String, controller: WMController) {
        pending.removeValue(forKey: name)?.task.cancel()
        lastEvaluated.removeValue(forKey: name)
        if controller.settings.workspaces.automaticNames.removeValue(forKey: name) != nil {
            refreshPresentation(for: [name], controller: controller)
        }
    }

    private func refreshPresentation(for names: [String], controller: WMController) {
        controller.requestWorkspaceBarRefresh()
        controller.refreshStatusBar()
        let manager = controller.workspaceManager
        let workspaceIds = Set(names.compactMap { manager.workspaceId(for: $0, createIfMissing: false) })
        controller.windowActionHandlerStorage?.refreshOverviewProjection(affectedWorkspaceIds: workspaceIds)
    }
}
