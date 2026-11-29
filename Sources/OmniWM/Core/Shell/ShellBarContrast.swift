// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import OmniWMShellCore

enum ShellBarContrast {
    case light, dark

    init(background: CGColor) {
        self = ShellRGBA(background).luminance >= Self.lightGround ? .light : .dark
    }

    var opposite: Self {
        self == .light ? .dark : .light
    }

    // Dark ink is calibrated for this minimum backdrop luminance.
    static let lightGround = 0.48
    private static let darkGround = 0.08

    static func gradientStops(opacity: Double) -> [(location: CGFloat, color: CGColor)] {
        let strength = CGFloat(min(max(opacity, 0), 1))
        return [
            (0, CGColor(srgbRed: 0, green: 0, blue: 0, alpha: strength)),
            (1, CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0))
        ]
    }

    static let shadowRadius: CGFloat = 0.75

    static var glyphShadow: CGColor {
        CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.24)
    }

    func adjust(_ colors: inout [CGColor]) {
        // Reserve headroom for text drawn over the partially transparent gradient.
        let ground = self == .light ? Self.lightGround : Self.darkGround
        // A gray secondary label disappears against wallpaper detail. Keep both text levels
        // opaque and let their font size and weight carry the hierarchy.
        let text = self == .dark ? 1.0 : 0.10
        let muted = self == .dark ? 0.96 : 0.16
        colors[ShellRole.foreground.rawValue] = ShellRGBA(red: text, green: text, blue: text).cgColor
        colors[ShellRole.secondaryForeground.rawValue] = colors[ShellRole.foreground.rawValue]
        colors[ShellRole.mutedForeground.rawValue] = ShellRGBA(red: muted, green: muted, blue: muted).cgColor
        let roles: [ShellRole] = [
            .accent, .success, .warning, .error, .focus,
            .red, .orange, .yellow, .green, .mint, .teal, .cyan, .blue, .indigo, .purple, .pink, .brown, .gray,
            .secondaryAccent, .tertiaryAccent
        ]
        for role in roles {
            colors[role.rawValue] = Self.ink(
                colors[role.rawValue], on: ground, minimumRatio: ShellRGBA.readableTextContrast
            )
        }
        // The focused workspace number is drawn directly on the corrected accent.
        colors[ShellRole.accentForeground.rawValue] = Self.ink(
            colors[ShellRole.accentForeground.rawValue], on: ShellRGBA(colors[ShellRole.accent.rawValue]).luminance,
            minimumRatio: ShellRGBA.readableTextContrast
        )
    }

    private static func ink(_ original: CGColor, on ground: Double, minimumRatio: Double) -> CGColor {
        var ink = ShellRGBA(original)
        ink.alpha = 1
        let gray = ground > 0.179 ? 0.0 : 1.0
        let target = ShellRGBA(red: gray, green: gray, blue: gray)
        // Move only as far toward black or white as the role needs.
        for step in 0 ... 100 {
            let candidate = ink.mixed(with: target, Double(step) / 100)
            let luminance = candidate.luminance
            if (max(luminance, ground) + 0.05) / (min(luminance, ground) + 0.05) >= minimumRatio {
                return candidate.cgColor
            }
        }
        return target.cgColor
    }
}

extension ShellWidgetSurface {
    func barGlyphShadow(_ handle: ElementHandle, paint: Paint) -> CGColor? {
        guard palette.barContrast == .dark, !paint.shadow.isVisible, paint.shadowRadius == 0,
              paint.material == 0, !paint.gradientSpecified else { return nil }
        let ink: CGColor?
        switch layout.core.kind(of: handle) {
        case .label,
             .symbol,
             .image:
            // A layer with a background or an outline casts a rectangular shadow.
            guard !paint.fill.isVisible, !paint.stroke.isVisible else { return nil }
            ink = palette.color(layout.core.content(of: handle).color, default: .foreground)
        case .path:
            ink = palette.color(paint.stroke) ?? palette.color(paint.fill)
        default:
            return nil
        }
        guard let ink else { return nil }
        return ShellRGBA(ink).luminance > 0.179 ? ShellBarContrast.glyphShadow : nil
    }
}
