// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension Bundle {
    public static let omniWMResources: Bundle = {
        // Native SwiftPM builds look beside the main bundle or in the build tree.
        // Installed apps keep this bundle in Contents/Resources with either backend.
        if let directory = Bundle.main.resourceURL,
           let packaged = Bundle(url: directory.appendingPathComponent("OmniWM_OmniWM.bundle"))
        {
            return packaged
        }
        return .module
    }()
}
