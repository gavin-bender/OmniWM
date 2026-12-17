// SPDX-License-Identifier: GPL-2.0-only

import AppKit

@MainActor
final class NativeMenuBarReveal {
    private var timer: Timer?

    func start(interval: TimeInterval = 0.1, _ sample: @escaping @MainActor () -> Void) {
        guard timer == nil else { return }
        sample()
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { sample() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    isolated deinit { stop() }
}

extension WorkspaceBarManager {
    func updateMenuBarRevealTracking(_ bars: [DesiredBarSurface]) {
        guard let controller else { return }
        monitorsYieldingToMenuBar = []
        nativeIslandMenuRevealDisplays = []
        for bar in bars where bar.isRetained {
            let resolved = controller.workspaceBarPresentation(for: bar.monitor)
            if WorkspaceBarGeometry.nativeIslandGap(on: bar.monitor, resolved: resolved) != nil {
                nativeIslandMenuRevealDisplays.insert(bar.monitor.id)
            } else if resolved.yieldToNativeMenuBar,
                      WorkspaceBarGeometry.effectivePosition(for: bar.monitor, resolved: resolved) == .overlappingMenuBar
            {
                monitorsYieldingToMenuBar.insert(bar.monitor.id)
            }
        }
        if let monitor = nativeIslandMenuRevealMonitor, !nativeIslandMenuRevealDisplays.contains(monitor) {
            nativeIslandMenuRevealMonitor = nil
            revealedMenuMonitors.remove(monitor)
        }
        if monitorsYieldingToMenuBar.isEmpty, nativeIslandMenuRevealDisplays.isEmpty {
            nativeMenuBarReveal.stop()
            mouseMenuRevealMonitor = nil
            revealedMenuMonitors = []
            return
        }
        nativeMenuBarReveal.start { [weak self] in
            guard let self, let controller = self.controller else { return }
            let pointer = controller.currentMouseLocation()
            let needsWindows = !monitorsYieldingToMenuBar.isEmpty || !nativeIslandMenuRevealDisplays.isEmpty
            var frames: [CGRect] = []
            var nativeIslandMenuIsOpen = false
            if needsWindows {
                guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
                    as? [[String: Any]] else { return }
                frames = Self.visibleNativeMenuBarFrames(in: windows)
                if nativeIslandMenuRevealMonitor != nil {
                    nativeIslandMenuIsOpen = Self.isNativeMenuOpen(in: windows, menuBarFrames: frames)
                }
            }
            updateNativeMenuBarVisibility(
                pointer: pointer,
                monitors: controller.workspaceManager.monitors,
                nativeMenuFrames: frames,
                nativeIslandMenuIsOpen: nativeIslandMenuIsOpen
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
        pointer: CGPoint, monitors: [Monitor], nativeMenuFrames: [CGRect], nativeIslandMenuIsOpen: Bool = false
    ) {
        let trackedDisplays = monitorsYieldingToMenuBar.union(nativeIslandMenuRevealDisplays)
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
        updateNativeIslandMenuReveal(pointer: pointer, monitors: monitors, menuIsOpen: nativeIslandMenuIsOpen)
        if let monitor = nativeIslandMenuRevealMonitor { revealed.insert(monitor) }
        guard revealedMenuMonitors != revealed else { return }
        let changed = revealedMenuMonitors.symmetricDifference(revealed)
        revealedMenuMonitors = revealed
        for bar in lastBars where changed.contains(bar.monitor.id) {
            applyVisibility(bar.visible, on: bar.monitor.id, pointer: pointer)
        }
        updateFullscreenItemHover(at: pointer)
    }

    private func updateNativeIslandMenuReveal(pointer: CGPoint, monitors: [Monitor], menuIsOpen: Bool) {
        if let active = nativeIslandMenuRevealMonitor,
           let monitor = monitors.first(where: { $0.id == active }),
           nativeIslandMenuRevealDisplays.contains(active),
           menuIsOpen || ((monitor.frame.minX ..< monitor.frame.maxX).contains(pointer.x)
                && (0 ... WorkspaceBarGeometry.menuBarHeight(for: monitor)).contains(monitor.frame.maxY - pointer.y))
        {
            return
        }

        // MenuBarEdgePush only lets the raw pointer reach this edge after sustained upward motion.
        nativeIslandMenuRevealMonitor = monitors.first { monitor in
            guard nativeIslandMenuRevealDisplays.contains(monitor.id),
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
        overlayMonitor.start(interval: 0.2) { [weak self] in
            self?.refreshOverlayDisplays()
        }
    }

    private func refreshOverlayDisplays() {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return }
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
            bar.nativeBackdrop?.overlayWindowNumber = matchingWindows[id]
        }
        shellHost?.overlayDisplays = Set(matchingWindows.keys)
        shellHost?.reconcileIslandWindows()
    }
}
