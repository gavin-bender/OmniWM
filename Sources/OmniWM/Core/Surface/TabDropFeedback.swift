// SPDX-License-Identifier: GPL-2.0-only

import AppKit
import ScreenCaptureKit

enum TabBarAction {
    case drag(CGPoint, released: Bool)
    case geometry(TabFrameDrag, point: CGPoint, released: Bool)
    case ungroupAll
    case detach
    case close
    case cancel
}

/// A single pointer-transparent panel shows either the insertion caret, the receiving
/// title bar, or the proposed free window frame. It never takes focus from the app.
@MainActor
final class TabDropFeedback {
    private var panel: NSPanel?

    private var capture: Task<Void, Never>?
    private var previewToken: WindowToken?

    func show(_ frame: CGRect, caret: Bool = false, window token: WindowToken? = nil) {
        let panel = panel ?? makePanel()
        let color = NSColor.controlAccentColor
        panel.contentView?.layer?.backgroundColor = color.withAlphaComponent(caret ? 1 : 0.12).cgColor
        panel.contentView?.layer?.borderColor = color.cgColor
        panel.contentView?.layer?.cornerRadius = caret ? 1.5 : 9
        if previewToken != token {
            clearPreview()
            previewToken = token
            if let token, PreviewCaptureMode.current.allowsCapture, ScreenCapturePermissionMonitor.shared.isGranted {
                panel.contentView?.layer?.contentsGravity = .resize
                capture = Task { [weak self] in
                    let size = CGSize(width: max(1, frame.width.rounded()), height: max(1, frame.height.rounded()))
                    let image = await Self.captureWindowImage(token: token, pixelSize: size, previews: .shared)
                    guard !Task.isCancelled, self?.previewToken == token else { return }
                    self?.panel?.contentView?.layer?.contents = image
                }
            } else if let token, PreviewCaptureMode.current.usesRealWindows {
                panel.contentView?.layer?.contentsGravity = .center
                panel.contentView?.layer?.contents = PreviewArtwork.icon(for: token.pid)
            }
        }
        panel.alphaValue = token == nil ? 1 : 0.82
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func clearPreview() {
        capture?.cancel()
        capture = nil
        previewToken = nil
        panel?.contentView?.layer?.contents = nil
    }

    func hide() {
        clearPreview()
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.transient, .ignoresCycle]
        panel.contentView?.wantsLayer = true
        panel.contentView?.layer?.masksToBounds = true
        panel.contentView?.layer?.borderWidth = 2
        self.panel = panel
        return panel
    }

    private static func captureWindowImage(
        token: WindowToken,
        pixelSize: CGSize,
        previews: PreviewCaptureCoordinator
    ) async -> CGImage? {
        guard PreviewCaptureMode.current.allowsCapture, let window = await previews.window(for: token).window else {
            FallbackFiringRecorder.shared.note(.capture, "dragGhostWindowMapMiss")
            return nil
        }
        let config = SCStreamConfiguration()
        config.width = Int(pixelSize.width)
        config.height = Int(pixelSize.height)
        config.showsCursor = false
        config.capturesAudio = false
        config.scalesToFit = true
        config.preservesAspectRatio = true
        config.ignoreShadowsSingleWindow = true
        do {
            return try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: window),
                configuration: config
            )
        } catch {
            ScreenCapturePermissionMonitor.shared.noteCaptureFailure(error)
            FallbackFiringRecorder.shared.note(.capture, "dragGhostCaptureException")
            return nil
        }
    }
}

struct TabFrameDrag {
    let start: CGPoint
    let frame: CGRect
    let handle: TabChromeHandle

    func frame(at point: CGPoint, minimum: CGSize, within bounds: CGRect = .infinite) -> CGRect {
        let dx = point.x - start.x
        let dy = point.y - start.y
        if handle == .grip { return frame.offsetBy(dx: dx, dy: dy) }
        let size = CGSize(width: min(frame.width, bounds.width), height: min(frame.height, bounds.height))
        let initial = bounds.isInfinite ? frame : FloatingFrameGeometry.clamped(CGRect(origin: frame.origin, size: size), in: bounds)
        var result = initial
        switch handle {
        case .left, .topLeft, .bottomLeft:
            result.size.width = min(max(minimum.width, initial.width - dx), max(1, initial.maxX - bounds.minX))
            result.origin.x = initial.maxX - result.width
        case .right, .topRight, .bottomRight:
            result.size.width = min(max(minimum.width, initial.width + dx), max(1, bounds.maxX - initial.minX))
        default: break
        }
        switch handle {
        case .top, .topLeft, .topRight:
            result.size.height = min(max(minimum.height, initial.height + dy), max(1, bounds.maxY - initial.minY))
        case .bottomLeft, .bottomRight:
            result.size.height = min(max(minimum.height, initial.height - dy), max(1, initial.maxY - bounds.minY))
            result.origin.y = initial.maxY - result.height
        default: break
        }
        return result
    }
}

enum TabChromeHandle {
    case grip, left, right, top, topLeft, topRight, bottomLeft, bottomRight

    static func corners(in bounds: CGRect, position: TabbedBarOptions.Position) -> [(CGRect, Self)] {
        let side = min(10, bounds.width / 2, bounds.height / 2)
        return [false, true].flatMap { right in
            [false, true].map { top in
                let rect = CGRect(x: right ? bounds.maxX - side : bounds.minX,
                                  y: top ? bounds.maxY - side : bounds.minY, width: side, height: side)
                let handle: Self = position == .left ? (top ? .topLeft : .bottomLeft) : (right ? .topRight : .topLeft)
                return (rect, handle)
            }
        }
    }

    static func hit(_ point: CGPoint, bounds: CGRect, gripWidth: CGFloat, position: TabbedBarOptions.Position) -> Self? {
        if let corner = corners(in: bounds, position: position).first(where: { $0.0.contains(point) }) { return corner.1 }
        guard position == .top else { return nil }
        if point.x < bounds.minX + 4 { return .left }
        if point.x >= bounds.maxX - 4 { return .right }
        if point.y < bounds.minY + 3 || point.y >= bounds.maxY - 3 { return .top }
        return point.x < gripWidth ? .grip : nil
    }
}
