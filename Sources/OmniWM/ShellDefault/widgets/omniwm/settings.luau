-- SPDX-License-Identifier: GPL-2.0-only
-- Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

return {
    options = {
        controlsSymbol = {
            type = "choice",
            title = "Symbol",
            default = "cogwheel",
            choices = { "cogwheel", "tiled-windows", "sliders", "apple-logo", "gb-signature", "gb-apple-cutout" },
        },
        iconColor = {
            type = "string",
            title = "Icon color",
            default = "#FFFFFFFF",
            maxLength = 9,
        },
    },
}
