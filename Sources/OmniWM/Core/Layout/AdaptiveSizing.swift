// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

/// Display eligibility uses logical points. Only placement uses the inset working area.
enum AdaptiveSizing {
    static let preferred = CGSize(width: SingleWindowFit.defaultWidth, height: SingleWindowFit.defaultHeight)
    static let automaticWidth = 2 * preferred.width
    // Allow a small shortfall for the menu bar, Dock and gaps before treating a row as full.
    static let minimumFitFraction: CGFloat = 0.94

    static func enabled(width: CGFloat, override: Bool?) -> Bool {
        override ?? (width >= automaticWidth)
    }

    static func singleWindow(_ fit: SingleWindowFit, explicit: Bool) -> SingleWindowFit {
        guard fit.mode == .fill, !explicit else { return fit }
        return SingleWindowFit(mode: .custom)
    }

    static func centered(_ size: CGSize, in bounds: CGRect) -> CGRect {
        let width = min(bounds.width, size.width)
        let height = min(bounds.height, size.height)
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }
}
