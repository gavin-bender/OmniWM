// SPDX-License-Identifier: GPL-2.0-only

import AppKit
import QuartzCore

/// Presents parked originals through translucent cutouts in an interactive
/// OmniWM panel. Only the panel receives input. No capture or image fallback.
@MainActor
final class ParkedPreviewPresenter {
    private let canLend: @MainActor (WindowHandle) -> Bool
    private weak var panel: NSWindow?
    private let parks: NativeParkedWindows
    private var session: UUID?
    private var restoringSessions: Set<UUID> = []
    private var task: Task<Void, Never>?
    private var destinations: [WindowToken: CGRect] = [:]
    private var mask: CAShapeLayer?
    private var revealed: [UInt32: CGRect] = [:]
    private var following: [UInt32: (handle: WindowHandle, rect: CGRect, clip: CGRect)] = [:]

    private weak var loweredTerminal: QuakeTerminalWindow?
    private var pendingVerification: Task<Void, Never>?
    private var allowsVisible = false
    private var closedPath: CGPath?
    var onReveal: ((Set<UInt32>) -> Void)?

    convenience init(controller: WMController, allowsVisible: Bool = false) {
        self.init(parks: controller.axManager.nativeParks) { [weak controller] handle in
            guard PreviewCaptureMode.current.usesRealWindows, let controller else { return false }
            let manager = controller.workspaceManager
            guard let entry = manager.entry(for: handle.token), !entry.observedState.isMinimized else { return false }
            let hidden = manager.hiddenState(for: handle.token)
            let onDesktop = allowsVisible && hidden == nil && entry.axRef != nil &&
                manager.visibleWorkspaceIds().contains(entry.workspaceId)
            return manager.handle(for: handle.token) === handle &&
                manager.layoutReason(for: handle.token) == .standard &&
                !manager.isScratchpadToken(handle.token) &&
                !manager.isWindowSuppressedByMacOS(handle.token) &&
                (hidden?.isScratchpad == false || onDesktop) &&
                !controller.layoutRefreshController.workspaceSwipe.isPresentingIncomingWindow(handle.token)
        }
        self.allowsVisible = allowsVisible
    }

    init(parks: NativeParkedWindows, canLend: @escaping @MainActor (WindowHandle) -> Bool) {
        self.parks = parks
        self.canLend = canLend
    }

    isolated deinit { stop() }

    func eligible(_ handle: WindowHandle) -> Bool {
        canLend(handle) && parks.canPreview(handle.token)
    }

    func sourceFrame(_ handle: WindowHandle, in screen: CGRect) -> CGRect? {
        guard allowsVisible, canLend(handle), let source = parks.visibleSource(handle.token) else { return nil }
        let frame = ScreenCoordinateSpace.toAppKit(rect: source)
        return ParkedPreview.canCover(frame, with: screen, displays: NSScreen.screens.map(\.frame)) ? frame : nil
    }

    private func coveredSource(_ handle: WindowHandle, in screen: CGRect) -> CGRect? {
        guard let source = sourceFrame(handle, in: screen) else { return nil }
        let visible = screen.intersection(source)
        guard visible.isEmpty || covers(visible) else { return nil }
        return ScreenCoordinateSpace.toWindowServer(rect: source)
    }

    private func lowerTerminal(in window: NSWindow, session: UUID) {
        guard allowsVisible, loweredTerminal == nil,
              let terminal = NSApp.windows.compactMap({ $0 as? QuakeTerminalWindow }).first(where: {
                  $0.isVisible && $0.frame.intersects(window.frame)
              }) else { return }
        terminal.lowerForPreviews(session)
        loweredTerminal = terminal
    }

    // Seal the apertures before restoring originals. The caller holds the
    // opaque panel in place until stop() completes.
    func seal() {
        task?.cancel()
        task = nil
        guard let shape = mask, let closedPath else { return }
        onReveal?([])
        animate(shape, from: shape.presentation()?.path ?? shape.path, to: closedPath, duration: 0.058)
    }

    func stop() {
        task?.cancel()
        task = nil
        pendingVerification?.cancel()
        pendingVerification = nil
        closedPath = nil
        if let mask, panel?.contentView?.layer?.mask === mask {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            panel?.contentView?.layer?.mask = nil
            CATransaction.commit()
            onReveal?([])
        }
        if let session { restoringSessions.insert(session) }
        for session in restoringSessions { parks.endPreviews(session) }
        restoringSessions = restoringSessions.filter { parks.hasPreviews(in: $0) }
        if let session { loweredTerminal?.restoreAfterPreviews(session) }
        loweredTerminal = nil
        session = nil
        destinations = [:]
        following = [:]
        revealed = [:]
        mask = nil
        panel = nil
    }

    var hasPendingRestoration: Bool {
        restoringSessions.contains { parks.hasPreviews(in: $0) }
    }

    func waitForRestoration() async {
        for session in restoringSessions {
            guard !Task.isCancelled else { return }
            await parks.waitForPreviewRestoration(in: session)
        }
    }

    /// Overview is already opaque when its cards settle. Keep one session and
    /// one mask across scroll frames, including changes to the visible set.
    func follow(in window: NSWindow, tiles: [OverviewRealWindowTile]) {
        guard allowsVisible, window.isVisible, !window.ignoresMouseEvents,
              let layer = window.contentView?.layer, layer.mask === mask,
              panel == nil || panel === window else {
            stop()
            return
        }
        var handles: [UInt32: WindowHandle] = [:]
        var proposed: [WindowToken: CGRect] = [:]
        var clips: [UInt32: CGRect] = [:]
        let displays = NSScreen.screens.map(\.frame)
        for tile in tiles {
            let handle = tile.handle
            guard tile.frame.width >= 24, tile.frame.height >= 24, window.frame.contains(tile.clip),
                  ParkedPreview.canCover(tile.frame, with: window.frame, displays: displays),
                  let id = UInt32(exactly: handle.token.windowId), handles[id] == nil,
                  !proposed.values.contains(where: { $0.intersects(tile.frame) }), canLend(handle) else { continue }
            handles[id] = handle
            proposed[handle.token] = tile.frame
            clips[id] = tile.clip
            if handles.count == 12 { break }
        }
        guard !proposed.isEmpty else { stop(); return }
        if destinations == proposed, following.count == handles.count,
           following.allSatisfy({ clips[$0.key] == $0.value.clip }),
           following.allSatisfy({ handles[$0.key] === $0.value.handle }) { return }
        let key = session ?? UUID()
        if session == nil { lowerTerminal(in: window, session: key) }
        session = key
        panel = window
        destinations = proposed
        var moving: [UInt32: CGRect] = [:]
        var entering: [WindowToken: CGRect] = [:]
        var sources: [WindowToken: CGRect] = [:]
        for (id, old) in following where handles[id] !== old.handle {
            parks.endPreview(id, session: key)
            revealed[id] = nil
        }
        for (id, handle) in handles {
            guard let tile = proposed[handle.token], let clip = clips[id] else { continue }
            let target = ScreenCoordinateSpace.toWindowServer(rect: tile.insetBy(dx: 2, dy: 2))
            if following[id]?.handle === handle {
                moving[id] = target
            } else {
                guard covers(clip) else { continue }
                if !eligible(handle) {
                    guard let source = coveredSource(handle, in: window.frame) else { continue }
                    sources[handle.token] = source
                }
                entering[handle.token] = target
            }
        }
        var records = parks.movePreviews(moving, session: key)
        let arrivals = parks.stagePreviews(entering, session: key, coveredSources: sources)
        for (id, record) in arrivals where parks.showPreview(id, session: key) {
            records[id] = record
        }
        for id in Set(following.keys).union(arrivals.keys) where records[id] == nil {
            parks.endPreview(id, session: key)
        }
        following = [:]
        for (id, record) in records {
            guard let handle = handles[id], let clip = clips[id] else { continue }
            let aperture = ScreenCoordinateSpace.toAppKit(rect: record.target).intersection(clip)
            guard aperture.width >= 4, aperture.height >= 4 else {
                parks.endPreview(id, session: key)
                continue
            }
            following[id] = (handle, aperture, clip)
        }
        refreshFollowing(key, on: layer, retry: true)
        guard session == key, task == nil else { return }
        let origin = window.frame
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, session == key else { return }
                guard panel?.frame == origin, let layer = panel?.contentView?.layer, layer.mask === mask else {
                    stop()
                    return
                }
                if pendingVerification == nil { refreshFollowing(key, on: layer, retry: false) }
            }
        }
    }

    static func motionSample(from previous: CGRect?, to current: CGRect) -> CGRect {
        guard let previous else { return current }
        let overlap = previous.intersection(current)
        guard overlap.width >= current.width * 0.75, overlap.height >= current.height * 0.75 else { return current }
        return overlap
    }

    private func refreshFollowing(_ key: UUID, on layer: CALayer, retry: Bool) {
        var visible: [UInt32: CGRect] = [:]
        // The Dock can acknowledge an order-in before the window is hittable.
        // Leave its tile covered for one frame without resetting other windows.
        for (id, item) in following {
            // The hit-test map can trail a transform by one refresh. During
            // motion sample points inside both positions. Still require the
            // exact new transform and check the entire tile on arrival/idle.
            let sample = retry ? Self.motionSample(from: revealed[id], to: item.rect) : item.rect
            let moved = retry && revealed[id] != nil && revealed[id] != item.rect
                && revealed[id]?.intersects(item.rect) == true
            if (retry || canLend(item.handle)), verified(sample, id: id, session: key, moving: moved) {
                visible[id] = item.rect
            } else if !retry {
                parks.endPreview(id, session: key)
                following[id] = nil
            }
        }
        guard !following.isEmpty else { stop(); return }
        if mask == nil || visible != revealed {
            installMask(Array(visible.values), on: layer, animated: false)
        }
        revealed = visible
        guard retry, visible.count < following.count, pendingVerification == nil else { return }
        pendingVerification = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled, let self, session == key else { return }
            pendingVerification = nil
            guard let layer = panel?.contentView?.layer, layer.mask === mask else { stop(); return }
            refreshFollowing(key, on: layer, retry: false)
        }
    }

    /// Rectangles are in AppKit screen coordinates. Skip overlapping, clipped,
    /// duplicate and very small tiles rather than risk exposing the original.
    func present(in window: NSWindow, tiles: [(WindowHandle, CGRect)]) {
        var proposed: [WindowToken: CGRect] = [:]
        for (handle, tile) in tiles where tile.width >= 24 && tile.height >= 24 && window.frame.contains(tile) {
            guard !proposed.values.contains(where: { $0.intersects(tile) }),
                  proposed[handle.token] == nil else { continue }
            proposed[handle.token] = tile
        }
        if session != nil, panel === window, destinations == proposed { return }
        stop()
        guard window.isVisible, !window.ignoresMouseEvents, window.contentView?.layer != nil,
              window.contentView?.layer?.mask == nil, !proposed.isEmpty else { return }
        // Bound synchronous Dock and WindowServer work on large workspaces.
        var candidates: [(WindowHandle, CGRect)] = []
        for (handle, rect) in tiles where proposed[handle.token] == rect && (allowsVisible || eligible(handle)) {
            candidates.append((handle, rect))
            if candidates.count == 12 { break }
        }
        guard !candidates.isEmpty else { return }
        let key = UUID()
        session = key
        panel = window
        lowerTerminal(in: window, session: key)
        destinations = proposed
        let origin = window.frame
        task = Task { @MainActor [weak self] in
            // Wait for AppKit to order the shield before borrowing any window.
            try? await Task.sleep(for: .milliseconds(35))
            guard !Task.isCancelled, self?.session == key else { return }
            guard self?.panel?.isVisible == true, origin == self?.panel?.frame else {
                self?.stop()
                return
            }
            var request: [WindowToken: CGRect] = [:]
            var handles: [UInt32: WindowHandle] = [:]
            var sources: [WindowToken: CGRect] = [:]
            for (handle, tile) in candidates {
                guard self?.covers(tile) == true, let id = UInt32(exactly: handle.token.windowId) else { continue }
                if self?.eligible(handle) != true {
                    guard let source = self?.coveredSource(handle, in: origin) else { continue }
                    sources[handle.token] = source
                }
                handles[id] = handle
                request[handle.token] = ScreenCoordinateSpace.toWindowServer(rect: tile.insetBy(dx: 2, dy: 2))
            }
            guard let staged = self?.parks.stagePreviews(request, session: key, coveredSources: sources), !staged.isEmpty else {
                self?.stop()
                return
            }
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled, self?.session == key else { return }
            var shown: [UInt32: CGRect] = [:]
            for (id, preview) in staged {
                let rect = ScreenCoordinateSpace.toAppKit(rect: preview.target)
                if self?.panel?.frame == origin, let handle = handles[id], self?.canLend(handle) == true,
                   self?.covers(rect) == true, self?.parks.showPreview(id, session: key) == true {
                    shown[id] = rect
                } else {
                    self?.parks.endPreview(id, session: key)
                }
            }
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled, self?.session == key else { return }
            var visible: [UInt32: CGRect] = [:]
            for (id, rect) in shown {
                if let handle = handles[id], self?.canLend(handle) == true,
                   self?.verified(rect, id: id, session: key) == true {
                    visible[id] = rect
                } else {
                    self?.parks.endPreview(id, session: key)
                }
            }
            guard !visible.isEmpty, let layer = self?.panel?.contentView?.layer, layer.mask == nil else {
                self?.stop()
                return
            }
            self?.onReveal?(Set(visible.keys))
            self?.installMask(Array(visible.values), on: layer)
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, session == key else { return }
                guard panel?.frame == origin, layer.mask === mask else { stop(); return }
                let remaining = visible.filter { id, rect in
                    guard let handle = handles[id], canLend(handle) else { return false }
                    return verified(rect, id: id, session: key)
                }
                guard !remaining.isEmpty else { stop(); return }
                guard remaining.count < visible.count else { continue }
                // Close only the lost cutouts before restoring their originals.
                installMask(Array(remaining.values), on: layer, animated: false)
                onReveal?(Set(remaining.keys))
                for id in visible.keys where remaining[id] == nil {
                    parks.endPreview(id, session: key)
                }
                visible = remaining
            }
        }
    }

    private func covers(_ rect: CGRect, expected: UInt32? = nil, moving: Bool = false) -> Bool {
        guard let panel, panel.isVisible, !panel.ignoresMouseEvents, panel.frame.contains(rect) else { return false }
        let inset = rect.insetBy(dx: min(4, rect.width / 3), dy: min(4, rect.height / 3))
        let points = [rect.center, CGPoint(x: inset.minX, y: inset.minY), CGPoint(x: inset.minX, y: inset.maxY),
                      CGPoint(x: inset.maxX, y: inset.minY), CGPoint(x: inset.maxX, y: inset.maxY)]
        let number = panel.windowNumber
        for (index, point) in points.enumerated() {
            // The shield is stationary. Check its front position at the center
            // during motion, and check the underlying window at all five points.
            if !moving || index == 0 {
                guard NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == number else { return false }
            }
            if let expected, NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: number) != Int(expected) {
                return false
            }
        }
        return true
    }

    private func verified(_ rect: CGRect, id: UInt32, session: UUID, moving: Bool = false) -> Bool {
        guard let panel else { return false }
        if moving {
            // movePreviews checked the owner, order and previous transform
            // synchronously. Check the result without querying the owner twice.
            return parks.movedPreviewMatches(id, session: session)
                && covers(rect, expected: id, moving: true)
        }
        guard covers(rect, expected: allowsVisible ? id : nil),
              parks.previewMatches(id, session: session, visible: true) else { return false }
        return allowsVisible || NSWindow.windowNumber(at: rect.center, belowWindowWithWindowNumber: panel.windowNumber) == Int(id)
    }

    private func installMask(_ rectangles: [CGRect], on layer: CALayer, animated: Bool = true) {
        guard let panel, let view = panel.contentView else { return }
        let canFold = allowsVisible && (animated || closedPath != nil)
        let path = CGMutablePath()
        let folded = CGMutablePath()
        path.addRect(layer.bounds)
        folded.addRect(layer.bounds)
        for rect in rectangles {
            let local = view.convert(panel.convertFromScreen(rect), from: nil)
            if allowsVisible {
                let radius = min(12, local.height * 0.08, local.width * 0.08)
                path.addRoundedRect(in: local, cornerWidth: radius, cornerHeight: radius)
                if canFold {
                    folded.addRoundedRect(in: local.insetBy(dx: local.width * 0.09, dy: local.height * 0.499),
                                          cornerWidth: 0.1, cornerHeight: 0.1)
                }
            } else {
                path.addRect(local)
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let cutouts = mask ?? CAShapeLayer()
        cutouts.frame = layer.bounds
        cutouts.path = path
        cutouts.fillRule = .evenOdd
        // Nonzero alpha keeps the cutout itself an input shield.
        cutouts.backgroundColor = NSColor.black.withAlphaComponent(0.08).cgColor
        cutouts.fillColor = NSColor.black.cgColor
        if mask == nil {
            layer.mask = cutouts
            mask = cutouts
        }
        CATransaction.commit()
        if canFold {
            closedPath = folded
            if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                animate(cutouts, from: folded, to: path, duration: 0.145)
            }
        }
    }

    private func animate(_ shape: CAShapeLayer, from: CGPath?, to: CGPath, duration: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let animation = CABasicAnimation(keyPath: "path")
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        shape.path = to
        shape.add(animation, forKey: "path")
        CATransaction.commit()
    }
}
