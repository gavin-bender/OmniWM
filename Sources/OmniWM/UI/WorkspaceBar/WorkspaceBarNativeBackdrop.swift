// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreImage

@MainActor
final class WorkspaceBarBackdropView: NSView {
    private var image: CGImage?
    private var region = CGRect(x: 0, y: 0, width: 1, height: 1)

    func update(_ image: CGImage?, region: CGRect) {
        guard self.image !== image || self.region != region else { return }
        self.image = image
        self.region = region
        if let image, let window {
            let opaque = image.alphaInfo == .noneSkipLast
            if window.isOpaque != opaque {
                window.backgroundColor = opaque ? .windowBackgroundColor : .clear
                window.isOpaque = opaque
            }
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image, region.width > 0, let context = NSGraphicsContext.current?.cgContext else { return }
        let width = bounds.width / region.width
        context.saveGState()
        context.clip(to: bounds)
        context.draw(image, in: CGRect(x: bounds.minX - region.minX * width, y: bounds.minY,
                                       width: width, height: bounds.height))
        context.restoreGState()
    }
}

@MainActor
final class WorkspaceBarNativeBackdrop {
    private struct Appearance: Equatable {
        let style: WorkspaceBarSnapshot.BackgroundStyle
        let opacity: Double
        let dark: Bool
        let reduceTransparency: Bool
    }

    private let panel: WorkspaceBarPanel
    private let view = WorkspaceBarBackdropView(frame: .zero)
    var overlayWindowNumber: Int? {
        didSet {
            if overlayWindowNumber != oldValue { orderBelowOverlay() }
        }
    }
    private(set) var wallpaper: CGImage?
    private var didLoadWallpaper = false
    private var lastFrame: CGRect?
    private var lastScreen: CGRect?
    private var lastScale: CGFloat?
    private var lastAppearance: Appearance?
    private var image: CGImage?

    init(panel: WorkspaceBarPanel = .defaultPanel()) {
        self.panel = panel
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        // Keep the shared gradient above the native menu's background and below the Island itself.
        panel.level = .statusBar
        panel.backgroundColor = .windowBackgroundColor
        panel.isOpaque = true
        panel.contentView = view
    }

    func invalidateWallpaper() {
        didLoadWallpaper = false
    }

    func update(instance: WorkspaceBarInstance, left: CGRect, right: CGRect, wallpaperProvider: () -> CGImage?) {
        guard let secondary = instance.secondary else { return }
        let screen = instance.monitor.frame
        let frame = left.union(right)
        let snapshot = instance.model.snapshot
        let dark = ShellAppearance.of(NSApplication.shared.effectiveAppearance).dark
        let appearance = Appearance(style: snapshot.backgroundStyle, opacity: snapshot.backgroundOpacity,
                                    dark: dark, reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
        let scale = instance.monitor.backingScale
        if lastScreen != screen || lastScale != scale { invalidateWallpaper() }
        if !didLoadWallpaper, appearance.style != .solidBlack {
            let next = wallpaperProvider()
            if next !== wallpaper { lastAppearance = nil }
            wallpaper = next
            didLoadWallpaper = true
        }
        let center = CGRect(x: left.maxX, y: frame.minY, width: right.minX - left.maxX, height: frame.height)
        if panel.frame != center { panel.setFrame(center, display: true) }
        if lastFrame != frame || lastScreen != screen || lastScale != scale || lastAppearance != appearance {
            lastFrame = frame
            lastScreen = screen
            lastScale = scale
            lastAppearance = appearance
            image = Self.render(
                wallpaper: wallpaper, screen: screen, band: frame, scale: scale,
                style: appearance.style, opacity: appearance.opacity, dark: appearance.dark,
                reduceTransparency: appearance.reduceTransparency
            )
        }
        instance.primary.setNativeBackdrop(image, region: Self.contentsRect(left, in: frame))
        secondary.setNativeBackdrop(image, region: Self.contentsRect(right, in: frame))
        view.update(image, region: Self.contentsRect(center, in: frame))
    }

    func setVisible(_ visible: Bool) {
        guard visible != panel.isVisible else { return }
        if visible {
            panel.orderFrontRegardless()
            orderBelowOverlay()
        } else {
            panel.orderOut(nil)
        }
    }

    private func orderBelowOverlay() {
        guard panel.isVisible, let overlayWindowNumber else { return }
        panel.order(.below, relativeTo: overlayWindowNumber)
    }

    func close() {
        panel.close()
    }

    static func contentsRect(_ segment: CGRect, in band: CGRect) -> CGRect {
        CGRect(x: (segment.minX - band.minX) / band.width, y: 0, width: segment.width / band.width, height: 1)
    }

    private static let imageContext = CIContext(options: [.cacheIntermediates: false])

    static func render(
        wallpaper: CGImage?, screen: CGRect, band: CGRect, scale: CGFloat,
        style: WorkspaceBarSnapshot.BackgroundStyle, opacity: Double, dark: Bool, reduceTransparency: Bool = false
    ) -> CGImage? {
        let width = Int((band.width * scale).rounded())
        let height = Int((band.height * scale).rounded())
        let alpha: CGImageAlphaInfo = style == .transparent ? .premultipliedLast : .noneSkipLast
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: alpha.rawValue)
        else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let backing = NSColor(white: dark ? 0.14 : 0.92, alpha: 1)
        context.setFillColor(style == .solidBlack ? NSColor.black.cgColor : backing.cgColor)
        context.fill(bounds)
        if style != .solidBlack, let wallpaper {
            let fit = max(screen.width / CGFloat(wallpaper.width), screen.height / CGFloat(wallpaper.height))
            let size = CGSize(width: CGFloat(wallpaper.width) * fit, height: CGFloat(wallpaper.height) * fit)
            let destination = CGRect(x: screen.midX - size.width / 2 - band.minX,
                                     y: screen.midY - size.height / 2 - band.minY, width: size.width, height: size.height)
            context.interpolationQuality = .high
            context.draw(wallpaper, in: CGRect(x: destination.minX * scale, y: destination.minY * scale,
                                              width: size.width * scale, height: size.height * scale))
        }
        switch style {
        case .solidBlack:
            break
        case .transparent:
            let isDark = wallpaper.flatMap { WorkspaceBarManager.wallpaperIsDark($0, behind: band, on: screen) } ?? dark
            if isDark, opacity > 0 {
                let stops = ShellBarContrast.gradientStops(opacity: opacity)
                if let gradient = CGGradient(colorsSpace: space, colors: stops.map(\.color) as CFArray,
                                             locations: stops.map(\.location)) {
                    context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: height), end: .zero, options: [])
                }
            }
            // Blend only the bottom edge with the actual desktop. The area over the native menus stays opaque.
            let blendDepth = min(band.height / 8, 8) * scale
            if blendDepth > 0.5, let mask = CGGradient(colorsSpace: space, colors: [
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0), NSColor.black.cgColor
            ] as CFArray, locations: nil) {
                context.setBlendMode(.destinationIn)
                context.drawLinearGradient(
                    mask, start: CGPoint(x: 0, y: 0.5), end: CGPoint(x: 0, y: blendDepth),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }
        case let .palette(fill, border):
            context.setFillColor(paletteColor(fill, dark: dark, opacity: opacity))
            context.fill(bounds)
            if let border {
                context.setStrokeColor(paletteColor(border, dark: dark, opacity: 1))
                context.setLineWidth(scale)
                context.stroke(bounds.insetBy(dx: scale / 2, dy: scale / 2))
            }
        case .material:
            if !reduceTransparency, let plate = context.makeImage() {
                let blurred = CIImage(cgImage: plate).clampedToExtent().applyingFilter(
                    "CIGaussianBlur", parameters: [kCIInputRadiusKey: 12 * scale]
                )
                if let image = imageContext.createCGImage(blurred, from: bounds) { context.draw(image, in: bounds) }
            }
            let tint = NSColor(white: dark ? 0.12 : 0.95, alpha: reduceTransparency ? 0.96 : 0.35 + opacity * 0.5)
            context.setFillColor(tint.cgColor)
            context.fill(bounds)
        }
        return context.makeImage()
    }

    private static func paletteColor(_ color: ShellThemeColor, dark: Bool, opacity: Double) -> CGColor {
        let selected = color.color(dark: dark)
        let resolve = {
            let rgb = selected.usingColorSpace(.sRGB) ?? selected
            return rgb.withAlphaComponent(rgb.alphaComponent * opacity).cgColor
        }
        guard let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) else { return resolve() }
        var resolved: CGColor?
        appearance.performAsCurrentDrawingAppearance { resolved = resolve() }
        return resolved ?? resolve()
    }
}
