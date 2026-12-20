// SPDX-License-Identifier: GPL-2.0-only

import AppKit
import CoreImage

/// Only consumes existing images. The shield must remain opaque even while
/// a wallpaper is loading, or a window moving into its tile would be visible.
@MainActor
final class WindowSwitcherWallpaper {
    private let files = OverviewWallpaperCache(captureWallpaper: { _ in nil })
    private var source: CGImage?
    private var size = CGSize.zero
    private var blurred: CGImage?
    private var rendering: Task<Void, Never>?

    func backdrop(
        in bounds: CGRect, display: CGDirectDisplayID?, palette: WindowSwitcherPalette, usesWallpaperSample: Bool = true
    ) -> CALayer {
        let gradient = CAGradientLayer()
        gradient.frame = bounds
        gradient.startPoint = CGPoint(x: 0, y: 1)
        gradient.endPoint = CGPoint(x: 1, y: 0)
        gradient.colors = palette.backdrop
        for (point, color) in [
            (CGPoint(x: 0.2, y: 0.9), palette.startGlow),
            (CGPoint(x: 0.79, y: 0.17), palette.endGlow)
        ] {
            let glow = CAGradientLayer()
            glow.frame = gradient.bounds
            glow.type = .radial
            glow.startPoint = point
            glow.endPoint = CGPoint(x: point.x + 0.58, y: point.y + 0.74)
            glow.colors = [color.cgColor, color.withAlphaComponent(0).cgColor]
            gradient.addSublayer(glow)
        }
        if let display {
            apply(to: gradient, display: display, tint: palette.wallpaperTint, usesWallpaperSample: usesWallpaperSample)
        }
        return gradient
    }

    private func apply(to backdrop: CALayer, display: CGDirectDisplayID, tint: [CGColor], usesWallpaperSample: Bool) {
        let sample = usesWallpaperSample && display == CGMainDisplayID()
            ? WallpaperSample.shared.image(for: CGDisplayBounds(display)) : nil
        let image = sample ?? files.fileImage(for: display, maxPixelSize: 1024)
        apply(image, to: backdrop, tint: tint)
    }

    func apply(_ image: CGImage?, to backdrop: CALayer, tint: [CGColor]) {
        rendering?.cancel()
        rendering = nil
        let bounds = backdrop.bounds.size
        if source !== image || size != bounds {
            source = image
            size = bounds
            blurred = nil
        }
        guard let image, bounds.width > 0, bounds.height > 0 else { return }
        if let blurred {
            install(blurred, on: backdrop, tint: tint)
            return
        }
        rendering = Task { [weak self, weak backdrop] in
            guard let result = await Self.render(image, for: bounds), !Task.isCancelled, let self else { return }
            blurred = result
            if let backdrop { install(result, on: backdrop, tint: tint) }
        }
    }

    @concurrent
    static func render(_ image: CGImage, for size: CGSize) async -> CGImage? {
        guard !Task.isCancelled, size.width > 0, size.height > 0 else { return nil }
        // Gaussian sigma is eight display points regardless of Retina scale.
        let scale = min(1, 1024 / max(size.width, size.height))
        let output = CGRect(x: 0, y: 0, width: ceil(size.width * scale), height: ceil(size.height * scale))
        let input = CIImage(cgImage: image)
        let fill = max(output.width / input.extent.width, output.height / input.extent.height)
        let transform = CGAffineTransform(a: fill, b: 0, c: 0, d: fill,
                                          tx: output.midX - input.extent.midX * fill,
                                          ty: output.midY - input.extent.midY * fill)
        let result = input.clampedToExtent().transformed(by: transform)
            .applyingGaussianBlur(sigma: 8 * scale)
        return CIContext(options: [.cacheIntermediates: false]).createCGImage(result, from: output)
    }

    private func install(_ image: CGImage, on backdrop: CALayer, tint: [CGColor]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let wallpaper = CALayer()
        wallpaper.frame = backdrop.bounds
        wallpaper.contents = image
        wallpaper.contentsGravity = .resizeAspectFill
        wallpaper.masksToBounds = true
        // Apply the current theme independently of the cached image.
        let dim = CAGradientLayer()
        dim.frame = wallpaper.bounds
        dim.colors = tint
        wallpaper.addSublayer(dim)
        backdrop.addSublayer(wallpaper)
        CATransaction.commit()
    }
}
