-- SPDX-License-Identifier: GPL-2.0-only

local look = require("../lib/look")
local battery = require("../lib/battery")
local wifi = require("../lib/wifi")

local home = { path = "M3 10L12 2L21 10V21H3Z M9 21V14H15V21" }
local networkIcons = {
    eduroam = { path = "M2 9L12 4L22 9L12 14Z M6 11V16Q12 21 18 16V11 M22 9V15" },
    mwireless = {
        path = "M2 4H8L12 10L16 4H22V7H20V17H22V20H15V17H17V10L12 16L7 10V17H9V20H2V17H4V7H2Z",
        filled = true,
    },
    ["627-tkd house"] = {
        path = "M12 2C12 6 17 7 17 12A5 5 0 0 1 7 12C7 10 8 8 10 7C9 10 13 10 12 2Z M4 17L20 22 M20 17L4 22",
    },
    bigshot3 = home,
    bigshot = home,
}

local function networkIcon(size, network)
    local color = if network.wired or network.connected then "foreground" else "secondaryForeground"
    local icon = not network.wired and network.power and network.connected and network.ssid
        and networkIcons[string.lower(network.ssid)]
    if icon then
        return ui.path{ w = size, h = size, viewBox = { 0, 0, 24, 24 }, d = icon.path,
            fill = if icon.filled then color else nil,
            border = if icon.filled then nil else color, borderWidth = if icon.filled then nil else size / 10 }
    end
    local symbol = if wifi.symbol then wifi.symbol(network)
        elseif network.wired then "network" elseif not network.power then "wifi.slash" else nil
    return look.glyph{ name = symbol or "wifi", size = size, color = color }
end

-- Leave the top quarter of the charge ring open for the four signal dots.
local function point(angle)
    local radians = math.rad(angle)
    return 12 + 10 * math.cos(radians), 12 + 10 * math.sin(radians)
end

local function arc(size, fraction, color)
    local x, y = point(-45)
    local sweep = 270 * fraction
    local endX, endY = point(-45 + sweep)
    return ui.path{ w = size, h = size, viewBox = { 0, 0, 24, 24 },
        d = string.format("M%.3f %.3f A10 10 0 %d 1 %.3f %.3f", x, y, if sweep > 180 then 1 else 0, endX, endY),
        border = color, borderWidth = size / 12 }
end

local function gauge(size, charge, network)
    local stack = { w = size, h = size }
    if charge then
        stack[#stack + 1] = arc(size, 1, "foreground/0.2")
        if charge.level > 0 then
            local color = if charge.plugged or charge.charging then "success"
                elseif charge.low then "error" else "foreground"
            stack[#stack + 1] = arc(size, math.min(charge.level, 100) / 100, color)
        end
    end
    if network then
        local lit = if network.wired then 4 elseif network.connected and network.rssi then network.level + 1 else 0
        for i = 1, 4 do
            local x, y = point(-135 + i * 18)
            stack[#stack + 1] = ui.box{ w = size / 10, h = size / 10, radius = size / 20,
                dx = (x - 12) * size / 24, dy = (y - 12) * size / 24,
                fill = if i <= lit then "foreground" else "foreground/0.2" }
        end
        stack[#stack + 1] = networkIcon(size * 0.46, network)
    elseif charge then
        stack[#stack + 1] = look.glyph{ name = charge.symbol, size = size * 0.46 }
    end
    return ui.stack(stack)
end

function render(ctx)
    local charge, network = battery.state(ctx), wifi.state(ctx)
    if not charge and not network then
        return ui.box{ w = 0, h = 0 }
    end
    local labels = {}
    if charge then
        table.insert(labels, charge.help)
    end
    if network then
        table.insert(labels, network.help)
    end
    local glyph = gauge(22 * look.scale(ctx), charge, network)
    return battery.animateBar(look.bar(ctx, { onClick = ui.popout, help = table.concat(labels, " · "),
        battery.withMode(ctx, charge, glyph) }))
end

function popout(ctx)
    local charge, network = battery.model(ctx), wifi.model(ctx)
    if not charge and not network then
        return ui.box{ w = 0, h = 0 }
    end
    local panel = { w = look.width + 28, backgroundShader = battery.background(charge), ui.row{ w = look.width, gauge(44, charge, network) } }
    if charge then
        panel[#panel + 1] = battery.content(ctx, look.width, charge)
    end
    if network then
        panel[#panel + 1] = wifi.content(ctx, look.width, network)
    end
    return look.panel(ctx, panel)
end
