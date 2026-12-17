// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

// Keep the original still available to the bar and Overview. Core Animation moves
// two soft color fields without decoding artwork or sampling the desktop per frame.
@MainActor
final class MusicGradientMotion {
    private var fields: [CAGradientLayer] = []
    private var image: CGImage?
    private var size: CGSize = .zero
    private(set) var level: Float = 0

    static func enabled(
        settings: KasetSettings, playing: Bool, animations: Bool, lowPower: Bool
    ) -> Bool {
        settings.desktop && settings.style == .gradient && settings.animate && playing && animations && !lowPower
    }

    func update(on canvas: CALayer, image: CGImage?) {
        guard let image, !canvas.bounds.isEmpty else {
            stop()
            return
        }
        guard self.image !== image || size != canvas.bounds.size else { return }
        stop()
        let colors = Self.palette(image)
        guard colors.count == 2 else { return }
        self.image = image
        size = canvas.bounds.size
        let side = max(size.width, size.height) * 0.94
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, color) in colors.enumerated() {
            let field = CAGradientLayer()
            field.type = .radial
            field.startPoint = CGPoint(x: 0.5, y: 0.5)
            field.endPoint = CGPoint(x: 1, y: 1)
            field.colors = [color, color.copy(alpha: 0) ?? color]
            field.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            field.opacity = 0.57
            // Opposing, closed paths keep the first and last frames continuous.
            let points = [(0.78, 0.25), (0.47, 0.36), (0.23, 0.70), (0.68, 0.65), (0.78, 0.25)]
            let positions = points.map { x, y in
                CGPoint(x: size.width * (index == 0 ? x : 1 - x), y: size.height * (index == 0 ? y : 1 - y))
            }
            field.position = positions[0]
            canvas.addSublayer(field)
            let path = CAKeyframeAnimation(keyPath: "position")
            path.values = positions.map { NSValue(point: $0) }
            path.calculationMode = .cubic
            path.duration = index == 0 ? 23 : 31
            path.repeatCount = .infinity
            path.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 24)
            field.add(path, forKey: "drift")
            fields.append(field)
        }
        CATransaction.commit()
    }

    func pulse(_ strength: Float) {
        let next = strength.isFinite ? min(1, max(0, strength)) : 0
        guard !fields.isEmpty, next != level else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(next > level ? 0.17 : 0.36)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        level = next
        for field in fields {
            field.opacity = 0.57 + 0.32 * next
            let scale = CGFloat(1 + 0.24 * next)
            field.transform = CATransform3DMakeScale(scale, scale, 1)
        }
        CATransaction.commit()
    }

    func stop() {
        guard !fields.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for field in fields {
            field.removeAllAnimations()
            field.removeFromSuperlayer()
        }
        CATransaction.commit()
        fields.removeAll()
        image = nil
        level = 0
    }

    private static func palette(_ image: CGImage) -> [CGColor] {
        guard let sample = CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let bytes = sample.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        sample.interpolationQuality = .high
        sample.draw(image, in: CGRect(x: 0, y: 0, width: 2, height: 2))
        return [4, 8].map { offset in
            func channel(_ index: Int) -> CGFloat { CGFloat(bytes[offset + index]) / 255 }
            return CGColor(red: channel(0), green: channel(1), blue: channel(2), alpha: 1)
        }
    }
}
