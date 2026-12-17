// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

struct HiddenBarShellDrawer {
    let isActive: @MainActor () -> Bool
    let isOpen: @MainActor () -> Bool
    let show: @MainActor ([HiddenBarGlyph], Monitor.ID?, HiddenBarPanelPlacement) -> Void
    let refresh: @MainActor ([HiddenBarGlyph]) -> Void
    let close: @MainActor (_ animated: Bool) -> Void
}

extension MenuBarItemKey {
    init?(shellID: String) {
        guard let separator = shellID.lastIndex(of: "#"), let ordinal = Int(shellID[shellID.index(after: separator)...])
        else {
            return nil
        }
        self.init(bundleID: String(shellID[..<separator]), ordinal: ordinal)
    }

    var shellID: String {
        "\(bundleID)#\(ordinal)"
    }
}

extension WorkspaceBarManager {
    func showHiddenBarMenu(_ key: MenuBarItemKey, origin: ShellCommandOrigin) {
        guard let hiddenBar = controller?.hiddenBarController else { return }
        guard let host = shellHost, let anchor = origin.anchor else {
            hiddenBar.activate(key)
            return
        }
        presentMenuBarDropdown(
            host: host, anchor: anchor, monitor: origin.monitor, session: hiddenBar.menuSession,
            open: { hiddenBar.openMenu(key, onOpen: $0) },
            activate: { [weak host] in
                host?.closePopout(animated: false)
                hiddenBar.activate(key)
            },
            onClose: { [weak self] in self?.updateShellHiddenBarPlacement() }
        )
    }

    func showMenuBarApp(_ key: MenuBarItemKey, origin: ShellCommandOrigin) {
        guard origin.widget == "control-center", let host = shellHost, let feed = host.feed,
              let parent = host.popout, parent.widget == origin.widget, parent.key.monitor == origin.monitor,
              let anchor = origin.anchor else { return }
        let monitor = origin.monitor
        let anchorSource = origin.anchorSource
        let apps = shellMenuBarApps
        if feed.data.menuBarApps.selected == key.shellID {
            host.closeHiddenBarMenu()
            return
        }
        let visible = apps.item(for: key)
        let hidden = feed.data.hiddenBar
        if visible?.target.bounds.isEmpty != false, hidden.enabled, hidden.available,
           hidden.items.contains(where: { $0.id == key.shellID }),
           let controller = controller?.hiddenBarController
        {
            presentMenuBarDropdown(
                host: host, anchor: anchor, monitor: monitor, session: controller.menuSession,
                appItem: key, anchorSource: anchorSource,
                open: { controller.openMenu(key, onOpen: $0) },
                activate: { [weak host] in
                    host?.closePopout(animated: false)
                    controller.activate(key)
                }
            )
            return
        }
        guard let item = visible, feed.data.menuBarApps.items.contains(where: { $0.id == key.shellID })
        else { return }
        let activate: () -> Void = { [weak self, weak host, weak parent] in
            guard let self else { return }
            var dismissed = false
            apps.activate(
                item, hold: menuBarHold, onCursorWarp: controller?.hiddenBarController.onCursorWarp,
                prepare: {
                    guard let host, let parent, host.popout === parent,
                          host.feed?.data.menuBarApps.selected == key.shellID else { return false }
                    host.closePopout(animated: false)
                    dismissed = true
                    return true
                },
                onFailure: {
                    guard let host else { return }
                    if dismissed, host.popout == nil {
                        _ = host.togglePopout(of: "control-center", on: monitor)
                    } else if host.feed?.data.menuBarApps.selected == key.shellID {
                        host.hiddenBarMenu?.update(page: Self.unavailableHiddenBarMenu)
                    }
                }
            )
        }
        presentMenuBarDropdown(
            host: host, anchor: anchor, monitor: monitor, session: apps.menuSession,
            appItem: key, anchorSource: anchorSource, retriesNatively: true,
            open: { apps.open(item, hold: menuBarHold, onOpen: $0) },
            activate: activate
        )
    }

    private func presentMenuBarDropdown(
        host: ShellWidgetHost,
        anchor: ShellAnchor,
        monitor: Monitor.ID,
        session: HiddenBarMenuSession,
        appItem: MenuBarItemKey? = nil,
        anchorSource: ShellAnchorSource? = nil,
        retriesNatively: Bool = false,
        open: (@escaping (HiddenBarMenuSession.OpenResult) -> Void) -> Void,
        activate: @escaping () -> Void,
        onClose: @escaping () -> Void = {}
    ) {
        let keepsParent = appItem != nil
        let data = host.feed?.data
        let appTitle = appItem.flatMap { key in
            data?.menuBarApps.items.first(where: { $0.id == key.shellID })?.name
                ?? data?.hiddenBar.items.first(where: { $0.id == key.shellID })?.name
        }
        let shown = host.showHiddenBarMenu(
            Self.hiddenBarMenuMessage("Loading…"),
            anchor: anchor,
            on: monitor,
            dismissWithinParent: keepsParent,
            anchorSource: anchorSource,
            onSelect: { [weak host, weak session] id in
                guard let host, let session else { return }
                switch session.select(id: id) {
                case .updated:
                    if let page = session.page {
                        host.hiddenBarMenu?.update(page: page)
                    }
                case .performed:
                    if keepsParent { host.closeHiddenBarMenu() }
                    else { host.closePopout(animated: false) }
                case .unavailable:
                    if keepsParent { activate() }
                    else { host.hiddenBarMenu?.update(page: Self.unavailableHiddenBarMenu) }
                case .ignored:
                    break
                }
            },
            onClose: { [weak host, weak session, weak apps = shellMenuBarApps] in
                session?.close()
                if keepsParent, let host { apps?.select(nil, host: host) }
                onClose()
            }
        )
        guard shown, let menu = host.hiddenBarMenu else {
            session.close()
            return
        }
        if let appItem { shellMenuBarApps.select(appItem, host: host) }
        open { [weak host, weak menu, weak session] result in
            guard let host, let menu, let session, host.hiddenBarMenu === menu else { return }
            switch result {
            case .menu:
                guard let page = session.page else { return }
                if keepsParent, !page.rows.contains(where: { !$0.separator }) {
                    activate()
                } else {
                    menu.update(page: HiddenBarMenuPage(
                        title: page.title ?? appTitle,
                        rows: page.rows,
                        backID: page.backID
                    ))
                }
            case .noMenu:
                activate()
            case .unavailable:
                if retriesNatively || (keepsParent && session.lastOpenFailedReading) {
                    activate()
                } else {
                    menu.update(page: Self.unavailableHiddenBarMenu)
                }
            }
        }
    }

    private static var unavailableHiddenBarMenu: HiddenBarMenuPage {
        hiddenBarMenuMessage("Unavailable")
    }

    private static func hiddenBarMenuMessage(_ message: String) -> HiddenBarMenuPage {
        HiddenBarMenuPage(title: nil, rows: [
            HiddenBarMenuRow(
                id: "", title: ShellLocalizer.string(message, []), enabled: false,
                mark: nil, shortcut: nil, submenu: false, separator: false
            )
        ], backID: nil)
    }

    func makeShellHiddenBarDrawer() -> HiddenBarShellDrawer {
        HiddenBarShellDrawer(
            isActive: { [weak self] in
                self?.shellHost?.hiddenBarWidget != nil
            },
            isOpen: { [weak self] in
                guard let host = self?.shellHost, let widget = host.hiddenBarWidget else { return false }
                return host.popout?.widget == widget
            },
            show: { [weak self] glyphs, monitor, placement in
                self?.showShellHiddenBar(glyphs, on: monitor, placement: placement)
            },
            refresh: { [weak self] glyphs in
                self?.publishShellHiddenBar(glyphs)
            },
            close: { [weak self] animated in
                self?.shellHost?.closePopout(animated: animated)
            }
        )
    }

    private func showShellHiddenBar(
        _ glyphs: [HiddenBarGlyph],
        on monitor: Monitor.ID?,
        placement: HiddenBarPanelPlacement
    ) {
        guard let host = shellHost, let widget = host.hiddenBarWidget, let hiddenBar = controller?.hiddenBarController,
              let monitor = monitor ?? controller?.workspaceManager.interactionMonitorId ?? lastBars.first?.monitor.id
        else {
            return
        }
        publishShellHiddenBar(glyphs, placement: placement)
        let panel = barsByMonitor[monitor].map(\.primary.panel)
        let anchor = panel.flatMap { $0.isVisible ? ShellAnchor(frame: $0.frame, level: $0.level) : nil }
        _ = host.togglePopout(of: widget, on: monitor, anchor: anchor, drawer: ShellPopoutDrawer(
            placement: placement,
            isExemptWindow: { [weak hiddenBar] in hiddenBar?.isExemptWindow($0) == true },
            isExemptPoint: { [weak hiddenBar, weak panel] point in
                if hiddenBar?.statusItems.containsStatusItem(at: point) == true { return true }
                guard let panel, panel.isVisible, panel.frame.contains(point) else { return false }
                return WorkspaceBarMenuButton.contains(windowPoint: panel.convertPoint(fromScreen: point), in: panel)
            },
            onJoin: { [weak self] in self?.setHiddenBarJoin($0) }
        ))
    }

    func updateShellHiddenBarPlacement() {
        guard let popout = shellHost?.popout, let bar = popout.drawerPlacement?.workspaceBar else { return }
        guard let placement = hiddenBarPanelPlacement(on: bar.monitorId) else {
            shellHost?.closePopout(animated: false)
            return
        }
        guard placement != popout.drawerPlacement else { return }
        guard controller?.hiddenBarController.menuSession.bundleID == nil else { return }
        popout.move(to: placement)
        shellHost?.closeHiddenBarMenu()
        controller?.hiddenBarController.publishGlyphs()
    }

    func publishShellHiddenBar(_ glyphs: [HiddenBarGlyph], placement explicit: HiddenBarPanelPlacement? = nil) {
        guard let host = shellHost, let settings = controller?.settings else { return }
        let placement = explicit ?? host.popout?.drawerPlacement
        var bitmaps: Set<String> = []
        let items = glyphs.map { glyph in
            let image = glyph.image.flatMap { Self.bitmap($0, size: glyph.size) }
            let id = image.map { "hidden-bar/\(glyph.key.shellID)/\(ObjectIdentifier($0).hashValue)" }
            if let id, let image {
                host.resources.setBitmap(image, for: id)
                bitmaps.insert(id)
            }
            return ShellHiddenBarItem(
                id: glyph.key.shellID,
                name: glyph.name,
                image: id,
                width: glyph.size.width,
                height: glyph.size.height
            )
        }
        for id in retiredShellHiddenBarBitmaps.subtracting(bitmaps) {
            host.resources.setBitmap(nil, for: id)
        }
        retiredShellHiddenBarBitmaps = shellHiddenBarBitmaps.subtracting(bitmaps)
        shellHiddenBarBitmaps = bitmaps
        host.updateHiddenBar(ShellHiddenBarData(
            enabled: settings.effectiveHiddenBarEnabled,
            available: controller?.hiddenBarController.isHidingAvailable == true,
            rehide: settings.hiddenBar.resolvedRehideIntervalSeconds,
            items: items,
            maxWidth: placement.map { Double($0.maxContentWidth) } ?? 0,
            maxHeight: placement.map { Double($0.maxContentHeight) } ?? 0,
            cell: Double(placement?.cellHeight ?? 20),
            vertical: placement?.isVertical == true
        ))
    }

    private static func bitmap(_ image: NSImage, size: CGSize) -> CGImage? {
        var rect = CGRect(origin: .zero, size: CGSize(width: size.width * 2, height: size.height * 2))
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }
}
