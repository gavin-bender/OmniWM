-- SPDX-License-Identifier: GPL-2.0-only
-- Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

return {
    theme = "native",
    leading = { "omniwm", "app-menu", "workspaces", "scratchpads" },
    center = { "active-window" },
    trailing = { "productivity", "media", "notifications", "volume", "battery-wifi", "control-center", "system-stats", "clock" },
    priority = { "workspaces", "app-menu", "omniwm", "clock", "control-center", "hidden-bar", "battery-wifi", "volume", "notifications", "scratchpads", "system-stats", "productivity", "media", "active-window" },
    hiddenBarWidget = "hidden-bar",
    systemStatsWidget = "system-stats",
    island = {
        root = "focus-ribbon",
        displays = "all",
        width = 620,
        height = 200,
        fullscreen = "hide",
    },
    workspaceBar = {
        position = "overlappingMenuBar",
        height = 32,
        fullWidth = true,
        reserveLayoutSpace = true,
        transparentBackground = false,
        backgroundOpacity = 0,
        showItemBackgrounds = false,
        showAccentHighlights = true,
        solidBlackBackground = false,
        showLabels = true,
        xOffset = 0,
        yOffset = 0,
        systemStatsButton = true,
    },
}
