-- SPDX-License-Identifier: GPL-2.0-only

local look = require("../lib/look")
local battery = require("../lib/battery")
local wifi = require("../lib/wifi")
local actions = require("../lib/actions")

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

local function disclosure(expanded)
    return look.glyph{ name = if expanded then "chevron.down" else "chevron.right", size = 11, color = "secondaryForeground" }
end

local function batteryHeader(panel, ctx, charge, network)
    local expanded = ctx.state.powerDetails
    if expanded == nil then expanded = charge.activeMode == "high" or charge.activeMode == "low" end
    local mode = if charge.powerMode == "low" then omniwm.l10n("Low")
        elseif charge.powerMode == "high" then omniwm.l10n("High")
        elseif charge.powerMode == "automatic" then omniwm.l10n("Automatic") else ""
    local status = charge.status .. (if charge.time then " · " .. charge.time else "")
    panel[#panel + 1] = ui.row{ w = look.width, gap = 10, pad = 4, radius = look.radius(9), hover = look.hover,
        onClick = function(next) next.state.powerDetails = not expanded end,
        gauge(44, charge, network),
        ui.column{ grow = 1, gap = 2, center = false,
            look.text{ text = charge.percent, size = 22, weight = "semibold" },
            look.text{ text = status, size = 11, color = "secondaryForeground", maxWidth = look.width - 154 } },
        look.text{ text = mode, size = 12, color = "secondaryForeground", maxWidth = 70 },
        disclosure(expanded) }
    if expanded then panel[#panel + 1] = battery.content(ctx, look.width, charge, true) end
end

local function networkLabel(name, description, width)
    return ui.column{ gap = 2, center = false, grow = 1,
        look.text{ text = name, size = 13, weight = "semibold", maxWidth = width },
        look.text{ text = description, size = 11, color = "secondaryForeground", maxWidth = width } }
end

local function currentNetwork(ctx, network)
    local expanded = ctx.state.networkDetails
    local open = ctx.data.wifi.security == "Open"
    local status = if network.personalHotspot then omniwm.l10n("Personal Hotspot")
        elseif open then omniwm.l10n("Connected · Open") else network.connectionStatus
    local group = { w = look.width, pad = 6,
        ui.row{ w = look.width - 12, gap = 10, pad = 6, radius = look.radius(8), hover = look.hover,
            onClick = function(next) next.state.networkDetails = not expanded end,
            ui.stack{ w = 32, h = 32, radius = look.radius(16), fill = "accent/0.18",
                networkIcon(18, { power = true, connected = true, ssid = network.ssid, personalHotspot = network.personalHotspot }) },
            networkLabel(network.name, status, look.width - 120),
            wifi.fan(network.level, 16, "foreground"), disclosure(expanded) } }
    if expanded then
        for _, entry in network.details do
            group[#group + 1] = wifi.detail(entry, look.width - 12)
        end
    end
    if open then
        group[#group + 1] = actions.row("safari", omniwm.l10n("Open sign-in page…"), "wifi sign-in", look.width - 12)
    end
    return look.group(group)
end

local function confirmOpen(item)
    return ui.column{ w = look.width - 12, pad = 6, gap = 8,
        look.text{ text = omniwm.l10n("“%@” is open. Check the name with the venue before joining.", item.ssid),
            size = 12, lines = 4, maxWidth = look.width - 24, color = "secondaryForeground" },
        ui.row{ w = look.width - 24, gap = 6,
            ui.row{ grow = 1, pad = 6, radius = look.radius(8), hover = look.hover,
                onClick = function(next) next.state.confirmNetwork = nil end,
                look.text{ text = omniwm.l10n("Cancel"), size = 12 } },
            ui.row{ grow = 1, pad = 6, radius = look.radius(8), hover = look.hover, fill = "accent",
                onClick = "wifi join " .. item.id,
                look.text{ text = omniwm.l10n("Join Network"), size = 12, weight = "medium", color = "accentForeground" } } } }
end

local function suggestion(ctx, item, joining)
    local key = string.lower(item.ssid)
    local description = if item.open then omniwm.l10n("Open")
        elseif key == "mwireless" then "U-M"
        elseif key == "eduroam" then omniwm.l10n("University roaming") else omniwm.l10n("Home")
    local confirmed = ctx.state.confirmNetwork == item.id
    local action = if joining then nil elseif item.open then function(next)
        next.state.confirmNetwork = if confirmed then nil else item.id
    end else "wifi join " .. item.id
    local row = { w = look.width - 12, gap = 8, pad = 6, radius = look.radius(8),
        hover = if action then look.hover else nil, onClick = action, help = item.ssid,
        ui.stack{ w = 32, h = 32, radius = look.radius(16), fill = "foreground/0.06",
            if item.open then look.glyph{ name = "globe", size = 17 }
            else networkIcon(18, { power = true, connected = true, ssid = item.ssid }) },
        networkLabel(item.ssid, description, look.width - 178) }
    if not item.open then
        row[#row + 1] = look.glyph{ name = "lock.fill", size = 11, color = "secondaryForeground" }
    end
    row[#row + 1] = wifi.fan(wifi.bars(item.rssi), 16, "foreground")
    row[#row + 1] = ui.row{ pad = 6, radius = look.radius(12), fill = "accent/0.14",
        look.text{ text = if joining == item.id then omniwm.l10n("Joining…") else omniwm.l10n("Join"),
            color = if joining and joining ~= item.id then "secondaryForeground" else "accent", size = 12, weight = "medium" } }
    return ui.row(row)
end

local function quickJoin(panel, ctx, network, quick)
    local status = if quick.scanning then omniwm.l10n("Scanning…")
        elseif quick.joining then omniwm.l10n("Joining…")
        elseif network.connected then network.status else network.connectionStatus
    local header = { w = look.width, gap = 4,
        look.text{ text = omniwm.l10n("Wi-Fi"), size = 14, weight = "semibold", grow = 1 },
        look.text{ text = status, size = 12, color = "secondaryForeground" } }
    if not quick.scanning and not quick.joining then
        header[#header + 1] = look.button("arrow.clockwise", "wifi scan", { help = omniwm.l10n("Refresh nearby networks") })
    end
    panel[#panel + 1] = ui.row(header)
    if network.wired then panel[#panel + 1] = actions.notice(omniwm.l10n("Ethernet"), look.width) end
    if network.connected then panel[#panel + 1] = currentNetwork(ctx, network) end
    if #quick.networks > 0 then
        local title = if quick.networks[1].open then omniwm.l10n("Nearby") else omniwm.l10n("Quick Join")
        panel[#panel + 1] = look.heading(title, look.width)
        local group = { w = look.width, gap = 2, pad = 6 }
        for _, item in quick.networks do
            group[#group + 1] = suggestion(ctx, item, quick.joining)
            if item.open and not quick.joining and ctx.state.confirmNetwork == item.id then
                group[#group + 1] = confirmOpen(item)
            end
        end
        panel[#panel + 1] = look.group(group)
    end
    if quick.failure then
        local message = if quick.failure == "scan" then omniwm.l10n("Couldn’t scan. Try refreshing.")
            else omniwm.l10n("Couldn’t join. Check your password or network profile in Wi-Fi Settings.")
        panel[#panel + 1] = look.text{ text = message, size = 12, lines = 3, maxWidth = look.width, color = "error" }
    end
    panel[#panel + 1] = actions.row("gearshape", omniwm.l10n("Wi-Fi Settings…"), wifi.settings, look.width)
end

function popout(ctx)
    local charge, network = battery.model(ctx), wifi.model(ctx)
    if not charge and not network then
        return ui.box{ w = 0, h = 0 }
    end
    local panel = { w = look.width + 28, backgroundShader = battery.background(charge), gap = 9 }
    if charge then
        batteryHeader(panel, ctx, charge, network)
    end
    if ctx.data.wifi and ctx.data.wifi.quickJoin then
        quickJoin(panel, ctx, network, ctx.data.wifi.quickJoin)
    elseif network then
        for _, action in network.actions do
            if action.prompt then
                action.text = omniwm.l10n("Allow Location access to show nearby Wi-Fi networks")
            end
        end
        panel[#panel + 1] = wifi.content(ctx, look.width, network)
    end
    return look.panel(ctx, panel)
end
