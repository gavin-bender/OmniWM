-- SPDX-License-Identifier: GPL-2.0-only
-- Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

return {
    capabilities = {
        network = { "api.notion.com" },
        purpose = "Reads your checklist and saves checkbox changes to its Notion page.",
    },
    options = {
        pageID = {
            type = "string",
            title = "Notion checklist page link",
            default = "",
            maxLength = 4096,
        },
        minutes = {
            type = "number",
            title = "Countdown duration (minutes)",
            default = 10,
            min = 1,
            max = 180,
            step = 1,
        },
        ringtone = {
            type = "choice",
            title = "Pomodoro alarm sound",
            default = "Radar",
            choices = { "Radar", "Alarm", "Beacon", "Chimes", "Marimba", "Opening", "Silk", "Silent" },
        },
    },
}
