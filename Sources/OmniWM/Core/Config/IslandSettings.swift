// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Observation

@MainActor @Observable
final class IslandSettings {
    @ObservationIgnored var onChange: (() -> Void)?

    var enabled = SettingsExport.Island.defaults().enabled {
        didSet { onChange?() }
    }

    var suppressMacOSDynamicIsland = SettingsExport.Island.defaults().suppressMacOSDynamicIsland {
        didSet { onChange?() }
    }

    func export() -> SettingsExport.Island {
        SettingsExport.Island(enabled: enabled, suppressMacOSDynamicIsland: suppressMacOSDynamicIsland)
    }

    func apply(_ values: SettingsExport.Island) {
        enabled = values.enabled
        suppressMacOSDynamicIsland = values.suppressMacOSDynamicIsland
    }
}
