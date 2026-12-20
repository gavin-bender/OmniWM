// SPDX-License-Identifier: GPL-2.0-only

import AppKit

@MainActor
final class WindowSwitcherStages {
    private struct Page {
        let tokens: [WindowToken]
        let layout: WindowSwitcherStageLayout
    }

    private var stages: [Monitor.ID: WindowSwitcherStage] = [:]
    private var pages: [Monitor.ID: Page] = [:]
    private var pendingExit: ((Bool) -> Void)?
    private var restoration: Task<Void, Never>?

    var visiblePanels: [NSPanel] { stages.values.filter(\.isVisible) }

    func display(
        _ content: WindowSwitcherPanel.Content,
        monitors: [Monitor],
        interactionMonitor: Monitor,
        makeStage: (Monitor.ID) -> WindowSwitcherStage
    ) {
        let monitorIds = Set(monitors.map(\.id))
        let groups = Dictionary(grouping: content.items) { item in
            item.monitorId.flatMap { monitorIds.contains($0) ? $0 : nil } ?? interactionMonitor.id
        }
        let selectionIndex = content.items.firstIndex { $0.handle.id == content.selected } ?? 0
        var nextPages: [Monitor.ID: Page] = [:]
        for monitor in monitors {
            let items = groups[monitor.id] ?? []
            guard !items.isEmpty || (content.items.isEmpty && monitor.id == interactionMonitor.id) else { continue }
            let tokens = items.map(\.handle.id)
            let selected = tokens.firstIndex { $0 == content.selected }
            let layout = WindowSwitcherStageLayout(
                size: monitor.frame.size, count: tokens.count,
                selected: selected ?? pages[monitor.id]?.layout.page.lowerBound ?? 0, footer: content.showsFooter
            )
            let stage = stages[monitor.id] ?? makeStage(monitor.id)
            stages[monitor.id] = stage
            nextPages[monitor.id] = Page(tokens: tokens, layout: layout)
            stage.display(
                .init(items: items, selected: content.selected, scope: content.scope,
                      hasCaptureAccess: false, showsFooter: content.showsFooter),
                screen: monitor.frame, layout: layout,
                displayId: monitor.displayId, selectionPosition: (selectionIndex, content.items.count)
            )
        }
        for id in pages.keys where nextPages[id] == nil { stages[id]?.hide() }
        pages = nextPages
    }

    func pageSelection(on monitor: Monitor.ID, selected: WindowToken?, direction: Int) -> WindowToken? {
        guard let page = pages[monitor] else { return nil }
        let size = WindowSwitcherStageLayout.pageSize
        let start = page.layout.page.lowerBound + direction * size
        guard page.tokens.indices.contains(start) else { return nil }
        let offset = page.tokens.firstIndex { $0 == selected }.map { $0 % size } ?? 0
        return page.tokens[min(start + offset, page.tokens.count - 1)]
    }

    func moveRow(in selection: inout WindowSwitcherSelection, reverse: Bool) {
        guard let selected = selection.selected,
              let page = pages.values.first(where: { $0.tokens.contains(selected) })
        else { return }
        selection.moveRow(columns: page.layout.columns, reverse: reverse, within: page.tokens)
    }

    func layoutWillChange(_ changes: [LayoutFrameChange], resumePreviews: Bool) {
        for stage in stages.values {
            stage.layoutWillChange(changes, resumePreviews: resumePreviews)
        }
    }

    func exit(completion: @escaping (Bool) -> Void) {
        pendingExit = completion
        let presented = pages.keys.compactMap { stages[$0] }
        var remaining = presented.count
        guard remaining > 0 else { completeExit(); return }
        for stage in presented {
            stage.exit { [weak self] in
                remaining -= 1
                if remaining == 0 { self?.completeExit() }
            }
        }
    }

    func hide(commitPending: Bool = false) {
        restoration?.cancel()
        restoration = nil
        for stage in stages.values { stage.hide() }
        pages.removeAll()
        let completion = pendingExit
        pendingExit = nil
        if commitPending { completion?(allRestored) }
    }

    func close() {
        hide()
        for stage in stages.values { stage.close() }
        stages.removeAll()
    }

    private var allRestored: Bool { stages.values.allSatisfy { !$0.hasPendingRestoration } }

    private func completeExit() {
        if allRestored {
            finishExit(restored: true)
            return
        }
        let pending = stages.values.filter(\.hasPendingRestoration)
        restoration = Task { @MainActor [weak self] in
            for stage in pending {
                guard !Task.isCancelled else { return }
                await stage.waitForRestoration()
            }
            guard !Task.isCancelled, let self else { return }
            finishExit(restored: allRestored)
        }
    }

    private func finishExit(restored: Bool) {
        let completion = pendingExit
        pendingExit = nil
        restoration = nil
        completion?(restored)
    }
}
