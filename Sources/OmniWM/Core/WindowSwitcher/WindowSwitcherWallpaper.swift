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

    func apply(to backdrop: CALayer, display: CGDirectDisplayID) {
        let sample = display == CGMainDisplayID() ? WallpaperSample.shared.image(for: CGDisplayBounds(display)) : nil
        let image = sample ?? files.fileImage(for: display, maxPixelSize: 1024)
        apply(image, to: backdrop)
    }

    func apply(_ image: CGImage?, to backdrop: CALayer) {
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
            install(blurred, on: backdrop)
            return
        }
        rendering = Task { [weak self, weak backdrop] in
            guard let result = await Self.render(image, for: bounds), !Task.isCancelled, let self else { return }
            blurred = result
            if let backdrop { install(result, on: backdrop) }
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

    private func install(_ image: CGImage, on backdrop: CALayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let wallpaper = CALayer()
        wallpaper.frame = backdrop.bounds
        wallpaper.contents = image
        wallpaper.contentsGravity = .resizeAspectFill
        wallpaper.masksToBounds = true
        // Give white labels contrast, keeping more of the wallpaper in the middle.
        let dim = CAGradientLayer()
        dim.frame = wallpaper.bounds
        dim.colors = [0.49, 0.32, 0.49].map { NSColor.black.withAlphaComponent($0).cgColor }
        wallpaper.addSublayer(dim)
        backdrop.addSublayer(wallpaper)
        CATransaction.commit()
    }
}
