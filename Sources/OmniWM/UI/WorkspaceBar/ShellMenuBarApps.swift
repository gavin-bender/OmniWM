// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices

@MainActor
final class ShellMenuBarApps {
    private static let revealSettleDelay: Duration = .milliseconds(250)

    private let service = MenuBarItemService()
    private lazy var forwarder = HiddenBarClickForwarder(itemService: service)
    let menuSession = HiddenBarMenuSession(allowsChangingLabel: true)
    private var scan: Task<Void, Never>?
    private var activation: Task<Void, Never>?
    private var activationGeneration = 0
    private var items = MenuBarItemResolution.empty
    private var bitmaps: Set<String> = []
    private var retiredBitmaps: Set<String> = []
    private var bitmapGeneration = 0

    func setDemand(_ demanded: Bool, host: ShellWidgetHost, hold: MenuBarAutohideHold? = nil) {
        guard demanded != (scan != nil) else { return }
        if demanded {
            service.start()
            scan = Task { [weak self, weak host] in
                var lastHiddenScan: Set<pid_t>?
                while !Task.isCancelled {
                    guard let self, let host else { return }
                    if activation == nil, host.feed?.data.menuBarApps.selected == nil {
                        lastHiddenScan = await refresh(host: host, hold: hold, lastHiddenScan: lastHiddenScan)
                    }
                    try? await Task.sleep(for: .seconds(5))
                }
            }
        } else {
            scan?.cancel()
            scan = nil
            if host.feed?.data.menuBarApps.selected != nil { host.closeHiddenBarMenu() }
            if activation == nil { service.stop() }
        }
    }

    func stop(host: ShellWidgetHost) {
        setDemand(false, host: host)
        activation?.cancel()
        forwarder.cancel()
        service.stop()
        items = .empty
        for id in bitmaps.union(retiredBitmaps) { host.resources.setBitmap(nil, for: id) }
        bitmaps = []
        retiredBitmaps = []
    }

    struct Item {
        let target: ResolvedMenuBarItem
        let siblings: [ResolvedMenuBarItem]
    }

    func item(for key: MenuBarItemKey) -> Item? {
        guard let siblings = items.itemsByBundleID[key.bundleID],
              let target = siblings.first(where: { $0.key == key }) else { return nil }
        return Item(target: target, siblings: siblings)
    }

    func select(_ key: MenuBarItemKey?, host: ShellWidgetHost) {
        guard let feed = host.feed else { return }
        var data = feed.data.menuBarApps
        data.selected = key?.shellID
        feed.setMenuBarApps(data)
    }

    func open(_ item: Item, hold: MenuBarAutohideHold?, onOpen: @escaping (HiddenBarMenuSession.OpenResult) -> Void) {
        readMenu(item, release: nil) { [weak self] result in
            guard result != .menu, item.target.hasMenu != false, let self,
                  let release = hold?.acquireMenuAccessIfHidden()
            else {
                onOpen(result)
                return
            }
            readMenu(item, release: release, onOpen: onOpen)
        }
    }

    private func readMenu(
        _ item: Item,
        release: (@MainActor () -> Void)?,
        onOpen: @escaping (HiddenBarMenuSession.OpenResult) -> Void
    ) {
        menuSession.acquire(
            target: .init(key: item.target.key, ownerPID: item.target.pid, cachedItems: item.siblings),
            resolve: { [weak self] in
                if release != nil { try? await Task.sleep(for: Self.revealSettleDelay) }
                guard !Task.isCancelled else { return nil }
                return await self?.resolve(item.target)
            },
            release: { _ in release?() },
            onOpen: onOpen
        )
    }

    func activate(
        _ item: Item, hold: MenuBarAutohideHold?, onCursorWarp: ((CGPoint) -> Void)?,
        prepare: @escaping () -> Bool, onFailure: @escaping () -> Void
    ) {
        let previous = activation
        previous?.cancel()
        activationGeneration += 1
        let generation = activationGeneration
        service.start()
        activation = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            forwarder.onCursorWarp = onCursorWarp
            let release = Task.isCancelled ? nil : hold?.acquireMenuAccessIfHidden()
            defer {
                release?()
                if generation == activationGeneration {
                    activation = nil
                    if scan == nil { service.stop() }
                }
            }

            if release != nil { try? await Task.sleep(for: Self.revealSettleDelay) }
            guard !Task.isCancelled, let freshItems = await resolve(item.target), !Task.isCancelled,
                  let target = HiddenBarActivationPolicy.activationTarget(
                      for: item.target.key, cachedItems: item.siblings, cachedIcons: [:],
                      freshItems: freshItems, freshIcons: [:], allowsChangingLabel: true
                  )
            else {
                if !Task.isCancelled { onFailure() }
                return
            }
            guard prepare() else { return }

            guard await forwarder.forward(to: target, fromMenuBarApps: true) else {
                if !Task.isCancelled { onFailure() }
                return
            }
            if release != nil { await waitForNativeMenu(owner: target.pid) }
        }
    }

    private func waitForNativeMenu(owner: pid_t) async {
        let hosts = HiddenBarRunningAppsSnapshot
            .menuOwnerPIDs(for: HiddenBarSettingsPolicy.protectedSystemHostBundleIDs)
        let pids = hosts.union([owner])
        let start = ContinuousClock.now
        try? await Task.sleep(for: .milliseconds(750))
        while !Task.isCancelled,
              !HiddenBarMenuGuardPolicy.menuGuardWatchdogExpired(elapsed: start.duration(to: ContinuousClock.now)),
              await service.isMenuOpen(ownerPIDs: pids) == true
        {
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    private func resolve(_ target: ResolvedMenuBarItem) async -> [ResolvedMenuBarItem]? {
        let bundle = target.key.bundleID
        let candidates = HiddenBarRunningAppsSnapshot.current().candidates.filter {
            $0.bundleID == bundle && $0.pid == target.pid
        }
        guard !candidates.isEmpty else { return nil }
        let fresh = await service.listItems(candidates: candidates)
        return fresh.itemsByBundleID[bundle]
    }

    private func refresh(
        host: ShellWidgetHost, hold: MenuBarAutohideHold?, lastHiddenScan: Set<pid_t>?
    ) async -> Set<pid_t>? {
        guard AXIsProcessTrusted() else {
            publish(.empty, icons: [:], trusted: false, host: host)
            return nil
        }
        let protected = HiddenBarSettingsPolicy.protectedSystemHostBundleIDs
        let candidates = NSWorkspace.shared.runningApplications.compactMap { app -> MenuBarAppCandidate? in
            guard !app.isTerminated, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  let bundleID = app.bundleIdentifier, !protected.contains(bundleID) else { return nil }
            return MenuBarAppCandidate(bundleID: bundleID, pid: app.processIdentifier)
        }
        let hiddenScan = hold?.needsTemporaryMenuAccess == true ? Set(candidates.map(\.pid)) : nil
        // Revealing every polling cycle would keep interrupting the hidden bar.
        if let hiddenScan, hiddenScan == lastHiddenScan { return lastHiddenScan }
        let release = candidates.isEmpty ? nil : hold?.acquireMenuAccessIfHidden()
        defer { release?() }
        if release != nil { try? await Task.sleep(for: Self.revealSettleDelay) }
        guard !Task.isCancelled else { return lastHiddenScan }
        let resolution = await service.listItems(candidates: candidates)
        guard !Task.isCancelled else { return lastHiddenScan }
        let icons = await HiddenBarIconCaptureService.captureVisible(
            resolution.items, timeout: HiddenBarIconCaptureService.captureDeadline
        )
        guard !Task.isCancelled, host.feed?.data.menuBarApps.selected == nil else { return lastHiddenScan }
        publish(resolution, icons: icons, trusted: true, host: host)
        return hiddenScan
    }

    private func publish(
        _ resolution: MenuBarItemResolution,
        icons: [MenuBarItemKey: CapturedIcon],
        trusted: Bool,
        host: ShellWidgetHost
    ) {
        items = resolution
        bitmapGeneration += 1
        var nextBitmaps: Set<String> = []
        let sorted = resolution.items.sorted {
            ($0.bounds.minX, $0.key.bundleID, $0.key.ordinal) < ($1.bounds.minX, $1.key.bundleID, $1.key.ordinal)
        }
        let entries = sorted.compactMap { item -> ShellHiddenBarItem? in
            let key = item.key
            guard let app = NSRunningApplication(processIdentifier: item.pid), !app.isTerminated,
                  app.bundleIdentifier == key.bundleID else { return nil }
            let icon = icons[key]
            let id = icon.map { _ in "menu-bar-apps/\(key.shellID)/\(bitmapGeneration)" }
            if let icon, let id {
                host.resources.setBitmap(icon.image, for: id)
                nextBitmaps.insert(id)
            }
            let appName = app.localizedName ?? key.bundleID
            let name = (resolution.itemsByBundleID[key.bundleID]?.count ?? 0) > 1
                ? item.semanticIdentity?.title ?? item.semanticIdentity?.accessibilityDescription ?? appName
                : appName
            return ShellHiddenBarItem(
                id: key.shellID, name: name, image: id,
                width: icon.map { Double($0.image.width) / Double($0.scale) } ?? 18,
                height: icon.map { Double($0.image.height) / Double($0.scale) } ?? 18,
                opensNatively: item.hasMenu == false
            )
        }
        for id in retiredBitmaps { host.resources.setBitmap(nil, for: id) }
        retiredBitmaps = bitmaps
        bitmaps = nextBitmaps
        host.feed?.setMenuBarApps(ShellMenuBarAppsData(loading: false, trusted: trusted, items: entries))
    }
}
