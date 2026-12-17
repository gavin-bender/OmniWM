// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Observation

@MainActor @Observable
final class IslandSettings {
    @ObservationIgnored var onChange: (() -> Void)?

    var enabled = SettingsExport.Island.defaults().enabled {
        didSet { onChange?() }
    }

    var compactMenuBar = SettingsExport.Island.defaults().compactMenuBar {
        didSet { onChange?() }
    }

    func export() -> SettingsExport.Island {
        SettingsExport.Island(enabled: enabled, compactMenuBar: compactMenuBar)
    }

    func apply(_ values: SettingsExport.Island) {
        enabled = values.enabled
        compactMenuBar = values.compactMenuBar
    }
}
