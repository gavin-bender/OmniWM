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
        monitorsYieldingToMenuBar = Set(bars.compactMap { bar in
            let resolved = controller.workspaceBarPresentation(for: bar.monitor)
            guard bar.isRetained, resolved.yieldToNativeMenuBar,
                  WorkspaceBarGeometry.nativeIslandGap(on: bar.monitor, resolved: resolved) == nil,
                  WorkspaceBarGeometry.effectivePosition(for: bar.monitor, resolved: resolved) == .overlappingMenuBar
            else { return nil }
            return bar.monitor.id
        })
        if monitorsYieldingToMenuBar.isEmpty {
            nativeMenuBarReveal.stop()
            mouseMenuRevealMonitor = nil
            revealedMenuMonitors = []
            return
        }
        nativeMenuBarReveal.start { [weak self] in
            guard let self, let controller = self.controller, let frames = Self.visibleNativeMenuBarFrames() else { return }
            updateNativeMenuBarVisibility(
                pointer: controller.currentMouseLocation(),
                monitors: controller.workspaceManager.monitors,
                nativeMenuFrames: frames
            )
        }
    }

    private static func visibleNativeMenuBarFrames() -> [CGRect]? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        let menuLevel = Int(CGWindowLevelForKey(.mainMenuWindow))
        // WindowServer moves its menu window on-screen during a reveal, including touchscreen reveals.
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

    func updateNativeMenuBarVisibility(pointer: CGPoint, monitors: [Monitor], nativeMenuFrames: [CGRect]) {
        let yieldingMonitors = monitors.filter { monitorsYieldingToMenuBar.contains($0.id) }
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
        guard revealedMenuMonitors != revealed else { return }
        let changed = revealedMenuMonitors.symmetricDifference(revealed)
        revealedMenuMonitors = revealed
        for bar in lastBars where changed.contains(bar.monitor.id) {
            applyVisibility(bar.visible, on: bar.monitor.id, pointer: pointer)
        }
        updateFullscreenItemHover(at: pointer)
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
        }
        shellHost?.overlayDisplays = Set(matchingWindows.keys)
        shellHost?.reconcileIslandWindows()
    }
}
