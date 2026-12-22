// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
final class TabRailManager {
    typealias SelectionHandler = (TabRailInfo, Int, WindowToken?) -> Void

    var onTabAction: ((TabRailInfo, WindowToken, TabBarAction) -> Void)?
    func dropRail(windowId: Int, at point: CGPoint, in workspace: WorkspaceDescriptor.ID)
        -> (target: WindowToken, before: WindowToken?, marker: CGRect)? {
        guard let window = railWindows.values.first(where: { $0.windowNumber == windowId && $0.isOrderedIn }),
              let info = railInfos.values.first(where: { railWindows[$0.key] === window }),
              info.workspaceId == workspace, info.styleOverride?.options != nil,
              let target = info.tabs.first(where: { $0.isActive })?.token,
              let slot = window.insertion(atScreen: point) else { return nil }
        return (target, slot.before, slot.marker)
    }

    var resolvePreviewHandle: ((WindowToken) -> WindowHandle?)?
    weak var previewHost: WMController?
    var onSelect: SelectionHandler?
    var ringOrderedAbove: (@MainActor (UInt32) -> UInt32?)?
    var onDrag: ((TabRailDrag) -> Void)?
    var acceptsDrags: (TabRailInfo) -> Bool = { _ in false }

    private var previewController: WorkspaceBarHoverPreviewController?
    private var previewOwner: TabRailKey?
    private let ownedWindowRegistry: OwnedWindowRegistry

    private var swipeRails = Set<TabRailKey>()
    private var railWindows: [TabRailKey: TabRailWindow] = [:]
    private var railInfos: [TabRailKey: TabRailInfo] = [:]
    private let motionPolicy: MotionPolicy
    private let appInfoCache: AppInfoCache
    private var style: TabRailStyle = .compact

    init(motionPolicy: MotionPolicy = MotionPolicy(), appInfoCache: AppInfoCache = AppInfoCache(),
         ownedWindowRegistry: OwnedWindowRegistry = .shared) {
        self.ownedWindowRegistry = ownedWindowRegistry
        self.motionPolicy = motionPolicy
        self.appInfoCache = appInfoCache
    }

    func updateRails(_ infos: [TabRailInfo], forceOrdering: Bool = false, style: TabRailStyle = .compact) {
        self.style = style
        var desiredKeys = Set<TabRailKey>()
        desiredKeys.reserveCapacity(infos.count)
        for info in infos where info.tabCount > 0 && (info.styleOverride ?? style) != .hidden && !swipeRails.contains(info.key) {
            desiredKeys.insert(info.key)
            railInfos[info.key] = info
            if railWindows[info.key] != nil || Self.isRenderable(visibleTileFrame: info.visibleTileFrame) {
                updateRail(info, forceOrdering: forceOrdering)
            }
        }

        desiredKeys.formUnion(swipeRails)
        let staleWindowKeys = railWindows.keys.filter { !desiredKeys.contains($0) }
        for key in staleWindowKeys {
            railWindows.removeValue(forKey: key)?.close()
        }
        let staleInfoKeys = railInfos.keys.filter { !desiredKeys.contains($0) }
        for key in staleInfoKeys {
            railInfos.removeValue(forKey: key)
        }
    }

    func applyAnimationGeometry(
        _ commands: [TabRailGeometryCommand],
        in workspaceId: WorkspaceDescriptor.ID? = nil
    ) {
        for command in commands {
            if let workspaceId, command.key.workspaceId != workspaceId {
                continue
            }
            guard !swipeRails.contains(command.key) else { continue }
            if let window = railWindows[command.key] {
                window.updateAnimationGeometry(command)
                continue
            }
            guard Self.isRenderable(visibleTileFrame: command.visibleTileFrame),
                  let info = railInfos[command.key]
            else {
                continue
            }
            let presentedInfo = TabRailInfo(
                workspaceId: info.workspaceId,
                owner: info.owner,
                plannedSeq: info.plannedSeq,
                tileFrame: command.tileFrame,
                visibleTileFrame: command.visibleTileFrame,
                tabCount: info.tabCount,
                activeVisualIndex: info.activeVisualIndex,
                activeWindowId: info.activeWindowId,
                tabs: info.tabs,
                orderingWindowId: command.orderingWindowId,
                displayFrame: command.displayFrame,
                styleOverride: info.styleOverride
            )
            railInfos[command.key] = presentedInfo
            updateRail(presentedInfo, forceOrdering: false)
        }
    }

    func presentSwipeRails(_ infos: [TabRailInfo], offset: CGVector, viewport: CGRect) {
        for info in infos {
            let frame = info.tileFrame.offsetBy(dx: offset.dx, dy: offset.dy)
            let visibleFrame = info.visibleTileFrame.offsetBy(dx: offset.dx, dy: offset.dy)
            let command = TabRailGeometryCommand(key: info.key, tileFrame: frame, visibleTileFrame: visibleFrame, displayFrame: viewport)
            swipeRails.insert(info.key)
            if let window = railWindows[info.key] {
                window.updateAnimationGeometry(command)
            } else if visibleFrame.intersects(viewport) {
                let translated = TabRailInfo(workspaceId: info.workspaceId, owner: info.owner, plannedSeq: info.plannedSeq,
                                             tileFrame: frame, visibleTileFrame: visibleFrame, tabCount: info.tabCount, activeVisualIndex: info.activeVisualIndex,
                                             activeWindowId: info.activeWindowId, tabs: info.tabs, displayFrame: viewport,
                                             styleOverride: info.styleOverride)
                updateRail(translated, forceOrdering: true)
            }
            railWindows[info.key]?.ignoresMouseEvents = true
        }
    }

    func releaseSwipeRails(_ infos: [TabRailInfo]) {
        guard !infos.isEmpty else { return }
        for info in infos {
            swipeRails.remove(info.key)
            railWindows[info.key]?.ignoresMouseEvents = false
        }
    }

    func containsWindowTabBar(at point: CGPoint) -> Bool {
        railInfos.values.contains { info in
            guard info.styleOverride?.options != nil, let window = railWindows[info.key], window.isOrderedIn else { return false }
            return window.appliedFrame.contains(point)
        }
    }

    func isResizing(_ token: WindowToken, in key: TabRailKey) -> Bool {
        railWindows[key]?.resizingToken == token
    }

    func cancelDrag() -> Bool {
        railWindows.values.contains { $0.cancelDrag() }
    }

    func existingWindow(for key: TabRailKey) -> NSWindow? {
        railWindows[key]
    }

    func rail(orderedAbove target: Int, at location: CGPoint?) -> TabRailWindow? {
        railWindows.values.first { $0.isOrderedAbove(target, at: location) }
    }

    func dragTarget(at point: CGPoint) -> TabRailDropTarget? {
        for index in railWindows.indices {
            guard let hit = railWindows[index].value.dragTarget(at: point) else { continue }
            let key = railWindows[index].key
            return TabRailDropTarget(
                workspaceId: key.workspaceId, owner: key.owner, token: hit.token, visualIndex: hit.visualIndex
            )
        }
        return nil
    }

    private func updateRail(_ info: TabRailInfo, forceOrdering: Bool) {
        let key = info.key
        let window = railWindows[key] ?? {
            let window = TabRailWindow(
                owner: info.owner, workspaceId: info.workspaceId, motionPolicy: motionPolicy, appInfoCache: appInfoCache
            )
            window.onTabAction = { [weak self] info, token, action in self?.onTabAction?(info, token, action) }
            window.onSelect = { [weak self] info, visualIndex, token in
                self?.onSelect?(info, visualIndex, token)
            }
            window.resolvePreviewHandle = { [weak self] token in self?.resolvePreviewHandle?(token) }
            window.onHoverPreview = { [weak self] target in self?.updateHoverPreview(target, owner: key) }
            window.ringOrderedAbove = { [weak self] in self?.ringOrderedAbove?($0) }
            window.onDrag = { [weak self] drag in
                self?.onDrag?(drag)
            }
            window.acceptsDrags = { [weak self] in self?.acceptsDrags($0) ?? false }
            railWindows[key] = window
            return window
        }()
        window.update(info: info, forceOrdering: forceOrdering, style: info.styleOverride ?? style)
    }

    private func updateHoverPreview(_ target: WorkspaceBarHoverTarget?, owner: TabRailKey) {
        guard let target else {
            if previewOwner == owner {
                previewController?.dismiss()
                previewOwner = nil
            }
            return
        }
        if previewController == nil {
            previewController = WorkspaceBarHoverPreviewController(
                capture: OverviewThumbnailCapture(consumer: .tabHover, maximumRetainedBytes: 24 * 1_024 * 1_024),
                makePanel: { [weak self, ownedWindowRegistry] in
                    WorkspaceBarPreviewPanel(ownedWindowRegistry: ownedWindowRegistry, surfaceId: "tab-hover-preview",
                                             controller: self?.previewHost)
                }
            )
        }
        previewController?.onSelect = { [weak self] handle in
            self?.previewHost?.focusWindowFromBar(handle: handle)
        }
        previewOwner = owner
        previewController?.hoverBegan(target)
    }

    func removeAll() {
        previewController?.shutdown()
        previewController = nil
        previewOwner = nil
        for (_, window) in railWindows {
            window.close()
        }
        railWindows.removeAll()
        swipeRails.removeAll()
        railInfos.removeAll()
    }

    static func isRenderable(visibleTileFrame: CGRect) -> Bool {
        !visibleTileFrame.isNull
            && visibleTileFrame.width >= TabRailMetrics.minVisibleIntersection
            && visibleTileFrame.height >= TabRailMetrics.minVisibleIntersection
    }
}
