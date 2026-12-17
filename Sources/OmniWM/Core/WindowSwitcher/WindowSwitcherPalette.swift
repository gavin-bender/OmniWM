// SPDX-License-Identifier: GPL-2.0-only

import AppKit

/// Resolve once per presentation. The wallpaper cache stores only the blur,
/// so changing palettes never requires another wallpaper sample.
@MainActor
struct WindowSwitcherPalette {
    let backdrop: [CGColor]
    let wallpaperTint: [CGColor]
    let card: [CGColor]
    let startGlow: NSColor
    let endGlow: NSColor
    let accent: NSColor
    let foreground: NSColor
    let secondary: NSColor
    let appearance: NSAppearance

    init(theme: ShellTheme, dark: Bool) {
        let drawing = dark ? ShellPalette.darkAppearance : ShellPalette.lightAppearance
        appearance = drawing
        func role(_ role: ShellRole) -> ShellRGBA {
            let color = theme.resolvedColor(role, dark: dark)
            var resolved = color.cgColor
            drawing.performAsCurrentDrawingAppearance { resolved = color.cgColor }
            var rgba = ShellRGBA(resolved)
            // A transparent theme surface must never expose a borrowed window.
            rgba.alpha = 1
            return rgba
        }

        let base = role(.background)
        let surface = role(.surface)
        let ink = role(.foreground)
        let highlight = role(.accent)
        let start: ShellRGBA
        let end: ShellRGBA
        if let gradient = theme.borderGradient, gradient.enabled {
            let stops = BorderConfig.resolvedGradient(gradient, isDark: dark)
            start = ShellRGBA(red: stops.start.red, green: stops.start.green, blue: stops.start.blue)
            end = ShellRGBA(red: stops.end.red, green: stops.end.green, blue: stops.end.blue)
        } else {
            start = highlight
            end = role(.tertiaryAccent)
        }
        backdrop = [base.mixed(with: start, 0.12).cgColor, surface.cgColor, base.mixed(with: end, 0.12).cgColor]
        startGlow = start.color.withAlphaComponent(0.20)
        endGlow = end.color.withAlphaComponent(0.18)
        wallpaperTint = [
            base.mixed(with: start, 0.18).color.withAlphaComponent(0.55).cgColor,
            base.color.withAlphaComponent(0.35).cgColor,
            base.mixed(with: end, 0.16).color.withAlphaComponent(0.55).cgColor
        ]
        card = [role(.elevatedSurface).mixed(with: start, 0.32).cgColor, surface.mixed(with: end, 0.12).cgColor]
        foreground = ink.color
        secondary = ink.mixed(with: role(.secondaryForeground), 0.42).color
        // Keep a low-contrast accent recognizable against the tinted cards.
        accent = (0 ... 10).lazy.map { highlight.mixed(with: ink, Double($0) / 10) }
            .first { $0.contrast(base) >= 3 && $0.contrast(surface) >= 3 }?.color ?? foreground
    }
}

private extension ShellRGBA {
    var color: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
}
