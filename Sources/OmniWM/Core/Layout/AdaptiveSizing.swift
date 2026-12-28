// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

enum AdaptiveWindowSize: String, CaseIterable, Codable {
    case fullHD = "1920x1080"
    case qhd = "2560x1440"

    static let standard = Self.qhd

    var size: CGSize {
        switch self {
        case .fullHD: CGSize(width: 1920, height: 1080)
        case .qhd: CGSize(width: 2560, height: 1440)
        }
    }

    var label: String {
        "\(Int(size.width)) × \(Int(size.height))"
    }
}

/// Display eligibility uses logical points. Only placement uses the inset working area.
enum AdaptiveSizing {
    static let automaticWidth: CGFloat = 3840
    // Allow a small shortfall for the menu bar, Dock and gaps before treating a row as full.
    static let minimumFitFraction: CGFloat = 0.94

    static func enabled(width: CGFloat, override: Bool?) -> Bool {
        override ?? (width >= automaticWidth)
    }

    static func singleWindow(_ fit: SingleWindowFit, explicit: Bool, preferred: CGSize) -> SingleWindowFit {
        guard fit.mode == .fill, !explicit else { return fit }
        return SingleWindowFit(mode: .custom, width: Double(preferred.width), height: Double(preferred.height))
    }

    static func centered(_ size: CGSize, in bounds: CGRect) -> CGRect {
        let width = min(bounds.width, size.width)
        let height = min(bounds.height, size.height)
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }
}
