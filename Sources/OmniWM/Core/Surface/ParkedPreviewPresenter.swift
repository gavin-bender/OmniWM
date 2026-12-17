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
    private var task: Task<Void, Never>?
    private var destinations: [WindowToken: CGRect] = [:]
    private var mask: CALayer?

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
        return screen.contains(frame) ? frame : nil
    }

    // Seal the apertures before restoring originals. The caller holds the
    // opaque panel in place until stop() completes.
    func seal() {
        task?.cancel()
        task = nil
        guard let shape = mask as? CAShapeLayer, let closedPath else { return }
        onReveal?([])
        animate(shape, from: shape.presentation()?.path ?? shape.path, to: closedPath, duration: 0.058)
    }

    func stop() {
        task?.cancel()
        task = nil
        closedPath = nil
        if let mask, panel?.contentView?.layer?.mask === mask {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            panel?.contentView?.layer?.mask = nil
            CATransaction.commit()
            onReveal?([])
        }
        if let session { parks.endPreviews(session) }
        session = nil
        destinations = [:]
        mask = nil
        panel = nil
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
                    guard let source = self?.sourceFrame(handle, in: origin), self?.covers(source) == true else { continue }
                    sources[handle.token] = ScreenCoordinateSpace.toWindowServer(rect: source)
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
                guard !Task.isCancelled, self?.session == key else { return }
                let valid = visible.allSatisfy { id, rect in
                    guard let handle = handles[id], self?.canLend(handle) == true else { return false }
                    return self?.verified(rect, id: id, session: key) == true
                }
                if self?.panel?.frame != origin || layer.mask !== self?.mask || !valid {
                    self?.stop()
                    return
                }
            }
        }
    }

    private func covers(_ rect: CGRect, expected: UInt32? = nil) -> Bool {
        guard let panel, panel.isVisible, !panel.ignoresMouseEvents, panel.frame.contains(rect) else { return false }
        let inset = rect.insetBy(dx: 4, dy: 4)
        let points = [rect.center, CGPoint(x: inset.minX, y: inset.minY), CGPoint(x: inset.minX, y: inset.maxY),
                      CGPoint(x: inset.maxX, y: inset.minY), CGPoint(x: inset.maxX, y: inset.maxY)]
        return points.allSatisfy { point in
            guard NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == panel.windowNumber else { return false }
            guard let expected else { return true }
            return NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: panel.windowNumber) == Int(expected)
        }
    }

    private func verified(_ rect: CGRect, id: UInt32, session: UUID) -> Bool {
        guard let panel, covers(rect, expected: allowsVisible ? id : nil), parks.previewMatches(id, session: session, visible: true) else { return false }
        return NSWindow.windowNumber(at: rect.center, belowWindowWithWindowNumber: panel.windowNumber) == Int(id)
    }

    private func installMask(_ rectangles: [CGRect], on layer: CALayer) {
        guard let panel, let view = panel.contentView else { return }
        let path = CGMutablePath()
        let folded = CGMutablePath()
        path.addRect(layer.bounds)
        folded.addRect(layer.bounds)
        for rect in rectangles {
            let local = view.convert(panel.convertFromScreen(rect), from: nil)
            if allowsVisible {
                let radius = min(12, local.height * 0.08, local.width * 0.08)
                path.addRoundedRect(in: local, cornerWidth: radius, cornerHeight: radius)
                folded.addRoundedRect(in: local.insetBy(dx: local.width * 0.09, dy: local.height * 0.499),
                                      cornerWidth: 0.1, cornerHeight: 0.1)
            } else {
                path.addRect(local)
            }
        }
        let cutouts = CAShapeLayer()
        cutouts.frame = layer.bounds
        cutouts.path = path
        cutouts.fillRule = .evenOdd
        // Nonzero alpha keeps the cutout itself an input shield.
        cutouts.backgroundColor = NSColor.black.withAlphaComponent(0.08).cgColor
        cutouts.fillColor = NSColor.black.cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.mask = cutouts
        mask = cutouts
        CATransaction.commit()
        if allowsVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            closedPath = folded
            animate(cutouts, from: folded, to: path, duration: 0.145)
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
