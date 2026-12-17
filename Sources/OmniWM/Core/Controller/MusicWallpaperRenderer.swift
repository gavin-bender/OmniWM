// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreImage
import ImageIO

enum MusicWallpaperRenderer {
    // The panels, bar and Overview all center-crop this same square still. Even an
    // ultrawide display needs very little detail for these two soft backgrounds.
    @concurrent
    static func render(_ cover: CGImage, style: KasetSettings.Style) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let source = CIImage(cgImage: cover)
        let size = CGFloat(min(1024, cover.width, cover.height))
        let crop = CGRect(
            x: (source.extent.width - size) / 2, y: (source.extent.height - size) / 2,
            width: size, height: size
        )
        switch style {
        case .blur:
            let blurred = source.clampedToExtent()
                .applyingGaussianBlur(sigma: size * 0.045)
                .applyingFilter("CIColorControls", parameters: [
                    kCIInputSaturationKey: 1.18, kCIInputBrightnessKey: -0.08
                ])
            return CIContext(options: [.cacheIntermediates: false]).createCGImage(blurred, from: crop)
        case .gradient:
            return gradient(cover)
        }
    }

    private static func gradient(_ cover: CGImage) -> CGImage? {
        // Downsample into four color regions. A diagonal wash and two soft pools
        // keep the composition recognizable even when the album is tightly cropped.
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let format = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let sample = CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8, space: space, bitmapInfo: format
        ), let bytes = sample.data?.assumingMemoryBound(to: UInt8.self),
        let canvas = CGContext(
            data: nil, width: 768, height: 768, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: format
        ) else { return nil }
        sample.interpolationQuality = .high
        sample.draw(cover, in: CGRect(x: 0, y: 0, width: 2, height: 2))
        func color(_ index: Int, _ brightness: CGFloat, alpha: CGFloat = 1) -> CGColor {
            let rgb = (0 ..< 3).map { CGFloat(bytes[index * 4 + $0]) / 255 }
            let mean = rgb.reduce(0, +) / 3
            let adjusted = rgb.map { min(1, max(0, mean + ($0 - mean) * 1.6) * brightness + 0.025) }
            return CGColor(red: adjusted[0], green: adjusted[1], blue: adjusted[2], alpha: alpha)
        }
        guard let wash = CGGradient(
            colorsSpace: space, colors: [color(0, 0.94), color(3, 0.44)] as CFArray, locations: nil
        ) else { return nil }
        canvas.drawLinearGradient(wash, start: CGPoint(x: 0, y: 768), end: CGPoint(x: 768, y: 0), options: [])
        for (index, center) in [(1, CGPoint(x: 670, y: 540)), (2, CGPoint(x: 90, y: 140))] {
            guard let pool = CGGradient(
                colorsSpace: space, colors: [color(index, 1), color(index, 1, alpha: 0)] as CFArray, locations: nil
            ) else { continue }
            canvas.drawRadialGradient(pool, startCenter: center, startRadius: 0, endCenter: center, endRadius: 580,
                                      options: [])
        }
        return canvas.makeImage()
    }
}
