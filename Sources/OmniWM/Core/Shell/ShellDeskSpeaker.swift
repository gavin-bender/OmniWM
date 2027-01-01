// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

enum ShellDeskSpeaker: String {
    case idle = "omniwm.speaker"
    case muted = "omniwm.speaker.mute"
    case low = "omniwm.speaker.wave.1"
    case medium = "omniwm.speaker.wave.2"
    case high = "omniwm.speaker.wave.3"

    func image(pointSize: CGFloat, tint: NSColor) -> NSImage {
        let size = NSSize(width: pointSize, height: pointSize)
        return NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.scaleBy(x: rect.width / 24, y: rect.height / 24)
            context.setFillColor(tint.cgColor)
            context.setStrokeColor(tint.cgColor)

            let x: CGFloat = self == .idle ? 6.5 : 0.5
            let box = CGRect(x: x, y: 3, width: 11, height: 18)
            context.addPath(CGPath(roundedRect: box, cornerWidth: 2.4, cornerHeight: 2.4, transform: nil))
            context.addEllipse(in: CGRect(x: x + 4, y: 15, width: 3, height: 3))
            context.addEllipse(in: CGRect(x: x + 2, y: 5, width: 7, height: 7))
            context.addEllipse(in: CGRect(x: x + 4, y: 7, width: 3, height: 3))
            context.fillPath(using: .evenOdd)

            context.setLineCap(.round)
            context.setLineWidth(2)
            switch self {
            case .idle:
                return true
            case .muted:
                context.move(to: CGPoint(x: 15, y: 9))
                context.addLine(to: CGPoint(x: 21, y: 15))
                context.move(to: CGPoint(x: 15, y: 15))
                context.addLine(to: CGPoint(x: 21, y: 9))
            case .low, .medium, .high:
                let center = CGPoint(x: 10, y: 12)
                let count = self == .low ? 1 : self == .medium ? 2 : 3
                for index in 0 ..< count {
                    let radius = 5 + CGFloat(index) * 3.75
                    context.move(to: CGPoint(x: center.x + radius * 0.8, y: center.y - radius * 0.6))
                    context.addQuadCurve(
                        to: CGPoint(x: center.x + radius * 0.8, y: center.y + radius * 0.6),
                        control: CGPoint(x: center.x + radius * 1.2, y: center.y)
                    )
                }
            }
            context.strokePath()
            return true
        }
    }
}
