// SPDX-License-Identifier: GPL-2.0-only

import AppKit

@MainActor
final class NativeMenuBarReveal {
    private var polling: Task<Void, Never>?

    func start(interval: Duration = .milliseconds(100), options: CGWindowListOption = [.optionOnScreenOnly],
               _ sample: @escaping @MainActor ([[String: Any]]) -> Void) {
        guard polling == nil else { return }
        polling = Task {
            while !Task.isCancelled {
                let next = ContinuousClock.now + interval
                if let windows = await Self.readWindows(options), !Task.isCancelled {
                    sample(windows)
                }
                try? await Task.sleep(until: next, clock: .continuous)
            }
        }
    }

    // A WindowServer round trip can take longer than a swipe frame. Keep just
    // one read in flight and hand its snapshot back to the main actor for UI work.
    @concurrent
    private nonisolated static func readWindows(_ options: CGWindowListOption) async -> sending [[String: Any]]? {
        CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]
    }

    func stop() {
        polling?.cancel()
        polling = nil
    }

    isolated deinit { stop() }
}

extension WorkspaceBarManager {
    func updateMenuBarRevealTracking(_ bars: [DesiredBarSurface]) {
        guard let controller else { return }
        monitorsYieldingToMenuBar = []
        edgeMenuRevealDisplays = []
        for bar in bars where bar.isRetained {
            let resolved = controller.workspaceBarPresentation(for: bar.monitor)
            if WorkspaceBarGeometry.nativeIslandGap(on: bar.monitor, resolved: resolved) != nil {
                edgeMenuRevealDisplays.insert(bar.monitor.id)
            } else if resolved.yieldToNativeMenuBar,
                      WorkspaceBarGeometry.effectivePosition(for: bar.monitor, resolved: resolved) == .overlappingMenuBar
            {
                monitorsYieldingToMenuBar.insert(bar.monitor.id)
            }
        }
        if let monitor = edgeMenuRevealMonitor, !edgeMenuRevealDisplays.contains(monitor) {
            edgeMenuRevealMonitor = nil
            revealedMenuMonitors.remove(monitor)
        }
        if monitorsYieldingToMenuBar.isEmpty, edgeMenuRevealDisplays.isEmpty {
            nativeMenuBarReveal.stop()
            mouseMenuRevealMonitor = nil
            revealedMenuMonitors = []
            return
        }
        nativeMenuBarReveal.start { [weak self] windows in
            guard let self, let controller = self.controller else { return }
            let frames = Self.visibleNativeMenuBarFrames(in: windows)
            let edgeMenuIsOpen = edgeMenuRevealMonitor != nil && Self.isNativeMenuOpen(in: windows, menuBarFrames: frames)
            updateNativeMenuBarVisibility(
                pointer: controller.currentMouseLocation(),
                monitors: controller.workspaceManager.monitors,
                nativeMenuFrames: frames,
                edgeMenuIsOpen: edgeMenuIsOpen
            )
        }
    }

    private static func visibleNativeMenuBarFrames(in windows: [[String: Any]]) -> [CGRect] {
        let menuLevel = Int(CGWindowLevelForKey(.mainMenuWindow))
        // The Window Server menu tracks the visible surface. MenuBarAgent
        // also leaves a status-level window on-screen while the menu is hidden.
        return windows.compactMap { window in
            guard window[kCGWindowLayer as String] as? Int == menuLevel,
                  window[kCGWindowOwnerName as String] as? String == "Window Server",
                  let alpha = window[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), !frame.isEmpty
            else { return nil }
            return ScreenCoordinateSpace.toAppKit(rect: frame)
        }
    }

    private static func isNativeMenuOpen(in windows: [[String: Any]], menuBarFrames: [CGRect]) -> Bool {
        let frames = menuBarFrames.map { ScreenCoordinateSpace.toWindowServer(rect: $0) }
        let windowInfos = HiddenBarMenuGuard.windowInfos(in: windows)
        var owners = HiddenBarRunningAppsSnapshot.menuOwnerPIDs(for: ["com.apple.MenuBarAgent", "com.apple.controlcenter"])
        if let frontmost = NSWorkspace.shared.frontmostApplication, frontmost.processIdentifier != getpid() {
            owners.insert(frontmost.processIdentifier)
        }
        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
        for window in windowInfos where window.layer == statusLevel && window.ownerPID != getpid() {
            if !window.bounds.isEmpty, frames.contains(where: { $0.contains(window.bounds) }) {
                owners.insert(window.ownerPID)
            }
        }
        return HiddenBarMenuGuard.isMenuOpen(windows: windowInfos, menuOwnerPIDs: owners, menuBarFrames: frames)
    }

    func updateNativeMenuBarVisibility(
        pointer: CGPoint, monitors: [Monitor], nativeMenuFrames: [CGRect], edgeMenuIsOpen: Bool = false
    ) {
        let trackedDisplays = monitorsYieldingToMenuBar.union(edgeMenuRevealDisplays)
        let yieldingMonitors = monitors.filter { trackedDisplays.contains($0.id) }
        var revealed = Set(yieldingMonitors.compactMap { monitor -> Monitor.ID? in
            let topEdge = CGRect(x: monitor.frame.minX, y: monitor.frame.maxY - 1, width: monitor.frame.width, height: 1)
            return nativeMenuFrames.contains { !$0.intersection(topEdge).isEmpty } ? monitor.id : nil
        })

        // Yield at the mouse reveal edge while macOS is still animating its menu into view.
        var edgeMonitor: Monitor.ID?
        if let monitor = pointer.monitorApproximation(in: monitors), monitorsYieldingToMenuBar.contains(monitor.id) {
            let distanceFromTop = monitor.frame.maxY - pointer.y
            let atRevealEdge = (0 ... 1).contains(distanceFromTop)
            let insideMenuStrip = (0 ... WorkspaceBarGeometry.menuBarHeight(for: monitor)).contains(distanceFromTop)
            if atRevealEdge || (mouseMenuRevealMonitor == monitor.id && insideMenuStrip) {
                edgeMonitor = monitor.id
                revealed.insert(monitor.id)
            }
        }
        mouseMenuRevealMonitor = edgeMonitor
        updateEdgeMenuReveal(pointer: pointer, monitors: monitors, menuIsOpen: edgeMenuIsOpen)
        if let monitor = edgeMenuRevealMonitor { revealed.insert(monitor) }
        guard revealedMenuMonitors != revealed else { return }
        let changed = revealedMenuMonitors.symmetricDifference(revealed)
        revealedMenuMonitors = revealed
        for bar in lastBars where changed.contains(bar.monitor.id) {
            applyVisibility(bar.visible, on: bar.monitor.id, pointer: pointer)
        }
        updateFullscreenItemHover(at: pointer)
    }

    private func updateEdgeMenuReveal(pointer: CGPoint, monitors: [Monitor], menuIsOpen: Bool) {
        if let active = edgeMenuRevealMonitor,
           let monitor = monitors.first(where: { $0.id == active }),
           edgeMenuRevealDisplays.contains(active),
           menuIsOpen || ((monitor.frame.minX ..< monitor.frame.maxX).contains(pointer.x)
                && (0 ... WorkspaceBarGeometry.menuBarHeight(for: monitor)).contains(monitor.frame.maxY - pointer.y))
        {
            return
        }

        // MenuBarEdgePush only lets the raw pointer reach this edge after sustained upward motion.
        edgeMenuRevealMonitor = monitors.first { monitor in
            guard edgeMenuRevealDisplays.contains(monitor.id),
                  (monitor.frame.minX ..< monitor.frame.maxX).contains(pointer.x),
                  (0 ... 1).contains(monitor.frame.maxY - pointer.y) else { return false }
            let pointAbove = CGPoint(x: pointer.x, y: monitor.frame.maxY + 0.5)
            return !monitors.contains { $0.id != monitor.id && $0.frame.contains(pointAbove) }
        }?.id
    }
}

extension WorkspaceBarManager {
    func updateOverlayMonitoring() {
        guard !barsByMonitor.isEmpty || !lastIslands.isEmpty else {
            overlayMonitor.stop()
            overlayWindows = [:]
            return
        }
        // Nonactivating system overlays can appear without a workspace activation or window notification.
        overlayMonitor.start(interval: .milliseconds(200), options: [.optionOnScreenOnly, .excludeDesktopElements]) { [weak self] windows in
            self?.refreshOverlayDisplays(windows)
        }
    }

    private func refreshOverlayDisplays(_ windows: [[String: Any]]) {
        let overlays = windows.compactMap { window -> (number: Int, frame: CGRect)? in
            guard window[kCGWindowLayer as String] as? Int == NSWindow.Level.statusBar.rawValue,
                  let number = window[kCGWindowNumber as String] as? Int,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  pid != getpid(),
                  let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                  ["com.apple.campo", "com.apple.Siri", "com.apple.Spotlight"].contains(id),
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds)
            else { return nil }
            return (number, frame)
        }
        let monitors = Set(barsByMonitor.keys).union(lastIslands.map { $0.monitor.id })
        var matchingWindows: [Monitor.ID: Int] = [:]
        for id in monitors {
            let bounds = CGDisplayBounds(id.displayId)
            matchingWindows[id] = overlays.first { $0.frame.intersects(bounds) }?.number
        }
        guard matchingWindows != overlayWindows else { return }
        overlayWindows = matchingWindows
        for (id, bar) in barsByMonitor {
            bar.primary.overlayWindowNumber = matchingWindows[id]
            bar.secondary?.overlayWindowNumber = matchingWindows[id]
        }
        shellHost?.overlayDisplays = Set(matchingWindows.keys)
        shellHost?.reconcileIslandWindows()
    }
}
