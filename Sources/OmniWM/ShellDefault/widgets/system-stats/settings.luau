-- SPDX-License-Identifier: GPL-2.0-only
-- Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

return {
    options = {
        homelabHost = {
            type = "string",
            title = "Homelab SSH host",
            default = "",
            maxLength = 253,
        },
    },
}
