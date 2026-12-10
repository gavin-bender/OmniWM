// SPDX-License-Identifier: GPL-2.0-only

import AppKit
import QuartzCore

/// Gives capture-free drag feedback for windows whose compositor transform is unavailable.
/// Real windows stay under workspace placement's ownership until the user commits.
@MainActor
final class WorkspaceSlideOutlines {
    private let panel: WorkspaceSwipePreviewPanel
    private let registry: OwnedWindowRegistry
    private let outgoing = CALayer()
    private let incoming = CALayer()
    private var offsets: (CGVector, CGVector)?

    init(members: [LiveWorkspaceSlide.Member], viewport: CGRect, registry: OwnedWindowRegistry) {
        self.registry = registry
        panel = WorkspaceSwipePreviewPanel(frame: viewport)
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: viewport.size)
        root.masksToBounds = true
        let view = NSView(frame: root.frame)
        view.wantsLayer = true
        view.layer = root
        panel.contentView = view

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.addSublayer(outgoing)
        root.addSublayer(incoming)
        for member in members {
            let outline = CALayer()
            outline.frame = member.layout.offsetBy(dx: -viewport.minX, dy: -viewport.minY)
            outline.cornerRadius = 9
            outline.borderWidth = 2
            outline.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.75).cgColor
            outline.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
            (member.incoming ? incoming : outgoing).addSublayer(outline)
        }
        CATransaction.commit()
        registry.register(panel, surfaceId: "workspace-swipe-outlines-\(panel.windowNumber)",
                          policy: .init(kind: .workspaceSwipe, hitTestPolicy: .passthrough,
                                        capturePolicy: .excluded, suppressesManagedFocusRecovery: false))
    }

    func update(source: CGVector, destination: CGVector) {
        if let offsets, offsets.0 == source, offsets.1 == destination { return }
        let firstFrame = offsets == nil
        offsets = (source, destination)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outgoing.setAffineTransform(.init(translationX: source.dx, y: source.dy))
        incoming.setAffineTransform(.init(translationX: destination.dx, y: destination.dy))
        CATransaction.commit()
        if firstFrame { panel.orderFrontRegardless() }
    }

    isolated deinit {
        registry.unregister(panel)
        panel.orderOut(nil)
        panel.close()
    }
}
