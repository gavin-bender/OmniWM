-- SPDX-License-Identifier: GPL-2.0-only
-- Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

spanIslands = true
interval = 1

local look = require("../lib/look")

local TRACK = "foreground/0.08"
local GRAPH = 40

local function secondaryHasContent(bar: Bar): boolean
    if #bar.scratchpads > 0 then
        return true
    end
    for _, workspace in ipairs(bar.workspaces) do
        if not workspace.focused then
            return true
        end
    end
    return false
end

-- A closed outline gives both ends round caps, including at the bar's smallest size.
local function rimPath(fraction)
    -- Reuse path strings for subpixel changes in the smoothed temperature.
    local sweep = math.round(270 * fraction * 10) / 10
    local angle = math.rad(45 - sweep)
    local x, y = math.cos(angle), math.sin(angle)
    local large = if sweep > 180 then 1 else 0
    return string.format("M80.406 80.406 A43 43 0 %d 0 %.3f %.3f A4 4 0 0 0 %.3f %.3f A35 35 0 %d 1 74.749 74.749 A4 4 0 0 0 80.406 80.406 Z",
        large, 50 + 43*x, 50 + 43*y, 50 + 35*x, 50 + 35*y, large)
end

local rim = rimPath(1)
local emptyRim = rimPath(0)
local pressureFractions = { fair = 0.15, serious = 0.48, critical = 1 }
local viewBox = { 0, 0, 100, 100 }

local function gauge(ctx, glyph)
    local size, ink = glyph.size, glyph.color or "foreground"
    local cpu, thermal = ctx.data.cpu, ctx.data.thermal
    local sustained = thermal and thermal.sustained
    local fraction = if sustained ~= nil then math.clamp((sustained - 45) / 40, 0, 1)
        else pressureFractions[ctx.data.thermalPressure] or 0
    local heat = if fraction == 0 then emptyRim elseif fraction == 1 then rim else rimPath(fraction)
    local step = math.round(math.clamp(cpu or 0, 0, 100) / 5)
    return ui.stack{ w = size, h = size,
        ui.path{ w = size, h = size, viewBox = viewBox, d = rim, fill = ink },
        ui.path{ w = size, h = size, viewBox = viewBox, d = heat,
            fill = if fraction == 1 then "error" else "warning",
            opacity = if fraction > 0 then 1 else 0, animate = { duration = 0.5, curve = "easeOut" } },
        ui.path{ w = size, h = size, viewBox = viewBox,
            d = "M48 23 Q50 19 52 23 L56 48 A6.3 6.3 0 1 1 44 48 Z", fill = ink,
            rotate = -135 + 270 * step / 20, animate = { duration = 2, curve = "easeOut" } } }
end

local function homelabHost(ctx: Context): string?
    local host = (ctx.data.settings or {}).homelabHost
    return if type(host) == "string" and string.find(host, "%S") then host else nil
end

local function homelabBadge(ctx: Context, gaugeSize: number)
    local remote = ctx.data.homelab
    if not remote or remote.status == "connecting" then return nil, nil end

    local offline = remote.status == "unavailable"
    local critical = remote.thermalPressure == "critical"
    if not offline and not critical and not remote.sustainedCPUSeconds then return nil, nil end

    local size = math.clamp(math.round(gaugeSize * 0.38), 5, 12)
    local color = if offline then "secondaryForeground" elseif critical then "error" else "blue"
    local symbol = ui.symbol{ name = "server.rack", w = size, h = size, size = size, weight = "semibold", color = color }
    local badge = ui.stack{ key = "homelab-badge", w = size + 2, h = size, dy = gaugeSize * 0.24 + size / 2,
        border = if offline then "secondaryForeground/0.6" else nil, borderWidth = 0.5, radius = 2, symbol }
    local help = if offline then omniwm.l10n("Homelab SSH unavailable")
        elseif critical then omniwm.l10n("Homelab thermal pressure is critical")
        else omniwm.l10n("Homelab under load")
    return badge, help
end

function render(ctx: Context)
    local bar = ctx.data.bar
    local style = bar.style
    if not style.statsButton or (bar.island ~= "all" and (bar.island == "secondary") ~= secondaryHasContent(bar)) then
        return ui.row{}
    end
    local behaviour = { onClick = ui.popout, help = omniwm.l10n("Show system stats") }
    local glyph = { name = "gauge.with.needle", size = look.px(ctx, "symbol") }
    local frame = look.systemStatsButton and look.systemStatsButton(ctx, glyph)
    local icon
    if look.symbols and look.symbols[glyph.name] then
        icon = if frame then look.glyph(glyph) else look.barGlyph(ctx, glyph)
    else
        if not frame and not style.vertical then glyph.size = look.px(ctx, "barSymbol") end
        icon = gauge(ctx, glyph)
    end
    if homelabHost(ctx) then
        local badge, badgeHelp = homelabBadge(ctx, glyph.size)
        icon.key = "system-stats-gauge"
        icon = ui.stack{ icon, badge }
        if badgeHelp then
            behaviour.help = behaviour.help .. "\n" .. badgeHelp
        end
    end
    local button
    if frame then
        frame[1] = icon
        button = ui.stack(frame)
    else
        local props = table.clone(behaviour)
        props[1] = icon
        button = look.bar(ctx, props)
    end
    for key, value in behaviour do
        button[key] = value
    end
    return button
end

local function rounded(bytes: number): number
    if bytes <= 0 then
        return 0
    end
    local scale = 10 ^ (math.floor(math.log10(bytes)) - 2)
    return math.round(bytes / scale) * scale
end

local function fraction(used: number, total: number): number?
    return if total > 0 then math.clamp(used / total, 0, 1) else nil
end

local function uptime(seconds: number): string
    local total = math.floor(seconds)
    local days = total // 86400
    local hours = (total % 86400) // 3600
    local minutes = (total % 3600) // 60
    if days > 0 then
        return omniwm.l10n("%lldd %lldh %lldm", days, hours, minutes)
    end
    if hours > 0 then
        return omniwm.l10n("%lldh %lldm", hours, minutes)
    end
    return omniwm.l10n("%lldm", minutes)
end

local function pressureName(pressure: string): string
    if pressure == "normal" then
        return omniwm.l10n("Normal")
    end
    return if pressure == "warning" then omniwm.l10n("Warning") else omniwm.l10n("Critical")
end

local function speed(ctx: Context, bytes: number?): string
    return ctx.format.bytes(bytes or 0, "file") .. "/s"
end

local function batteryStatus(ctx: Context): string
    local power = ctx.data.power
    if power and power.charged then
        return omniwm.l10n("Fully charged")
    end
    if ctx.data.charging then
        return omniwm.l10n("Charging")
    end
    local remaining = power and power.remaining
    if not remaining then
        return "…"
    end
    return if remaining >= 60 then omniwm.l10n("%lldh %lldm", remaining // 60, remaining % 60)
        else omniwm.l10n("%lldm", remaining)
end

local function sparkline(values: { number }, width: number, height: number, top: number): string?
    if #values < 2 then
        return nil
    end
    local parts = table.create(#values)
    for index, value in values do
        local x = (index - 1) * width / (#values - 1)
        local y = height - math.clamp(value / top, 0, 1) * height
        parts[index] = string.format("%s %.2f %.2f", index == 1 and "M" or "L", x, y)
    end
    return table.concat(parts, " ")
end

local function model(ctx: Context)
    local data = ctx.data
    local system = data.system
    local thermal = data.thermal
    local cpu = data.cpu and data.cpu / 100
    local gpu = data.gpu and data.gpu / 100
    local loading = omniwm.l10n("Loading…")
    local m = {}
    m.cpu = { title = omniwm.l10n("CPU"), symbol = "cpu", value = cpu,
        detail = cpu and omniwm.l10n("Total processor") or omniwm.l10n("Waiting for delta"),
        temperature = thermal and thermal.cpu }
    m.gpu = { title = omniwm.l10n("GPU"), symbol = "cube", value = gpu,
        detail = thermal and thermal.gpuName
            or (gpu and omniwm.l10n("Device utilization") or omniwm.l10n("Unavailable")),
        temperature = thermal and thermal.gpu }
    m.memory = { title = omniwm.l10n("Memory"), symbol = "memorychip",
        value = data.memory and data.memory / 100, detail = loading }
    m.disk = { title = omniwm.l10n("Disk"), symbol = "internaldrive",
        value = data.disk and data.disk / 100, detail = loading }
    if system then
        local memory = system.memory
        m.memory.value = fraction(memory.used, memory.total)
        m.memory.detail = ctx.format.bytes(memory.used) .. " / " .. ctx.format.bytes(memory.total)
        if memory.pressure then
            m.memory.pressure = memory.pressure
            m.memory.detail ..= " · " .. pressureName(memory.pressure)
        end
        local disk = system.disk
        m.disk.value = fraction(disk.used, disk.total)
        m.disk.detail = ctx.format.bytes(disk.used, "file") .. " / " .. ctx.format.bytes(disk.total, "file")
            .. " · " .. omniwm.l10n("%@ free", ctx.format.bytes(rounded(math.max(disk.total - disk.used, 0)), "file"))
        m.host = { name = system.host.name, chip = system.host.chip, model = system.host.model, os = system.host.os,
            uptime = uptime(system.uptime) }
        m.displays = {}
        for _, display in ipairs(system.displays) do
            m.displays[#m.displays + 1] =
                omniwm.l10n("%@ @ %lld Hz", string.format("%d×%d", display.w, display.h), display.hz)
        end
        if #m.displays == 0 then
            m.displays[1] = omniwm.l10n("Display data unavailable")
        end
    end
    m.metrics = { m.cpu, m.gpu, m.memory, m.disk }
    for _, metric in m.metrics do
        metric.percent = metric.value and ctx.format.percent(metric.value) or "—"
        metric.warn = metric.value ~= nil and metric.value >= 0.9
        metric.hot = metric.temperature ~= nil and metric.temperature > 90
        metric.temperatureText = metric.temperature
            and string.format("%s°C", ctx.format.number(metric.temperature, 0)) or nil
    end
    local history = data.networkHistory
    m.network = { down = speed(ctx, data.network and data.network.down), up = speed(ctx, data.network and data.network.up),
        total = history and string.format("↓%s ↑%s", ctx.format.bytes(history.received, "file"),
            ctx.format.bytes(history.sent, "file")) or "…" }
    if history and #history.down >= 2 then
        local top = 1024
        for _, value in history.down do
            top = math.max(top, value)
        end
        for _, value in history.up do
            top = math.max(top, value)
        end
        m.network.graph = function(width: number, height: number): (string?, string?)
            return sparkline(history.down, width, height, top), sparkline(history.up, width, height, top)
        end
    end
    if data.battery then
        local level = math.clamp(data.battery / 100, 0, 1)
        local plugged = data.power ~= nil and data.power.source == "ac"
        m.battery = { level = level, percent = ctx.format.percent(level), charging = data.charging,
            status = batteryStatus(ctx), low = level <= 0.2 and not data.charging,
            symbol = look.batterySymbol(level * 100, data.charging or plugged) }
    end
    return m
end

local function line(symbol: string, label: string, value: string, inner: number)
    return ui.row{ w = inner, gap = 8,
        look.glyph{ name = symbol, w = 16, h = 16, color = "secondaryForeground" },
        look.text{ text = label, size = 13, grow = 1 },
        look.text{ text = value, size = 13, weight = "medium" } }
end

local function header(m, width: number)
    if not m.host then
        return look.heading(omniwm.l10n("System"), width)
    end
    return ui.row{ w = width, gap = 10,
        look.glyph{ name = "desktopcomputer", w = 24, h = 24 },
        ui.column{ gap = 3, center = false, grow = 1,
            look.text{ text = m.host.name, size = 14, weight = "semibold", maxWidth = width - 110 },
            look.text{ text = m.host.chip, size = 12, color = "secondaryForeground", maxWidth = width - 110 } },
        look.text{ text = m.host.uptime, size = 11, color = "secondaryForeground" } }
end

local function meter(metric, inner: number)
    local title = { w = inner, gap = 8,
        look.glyph{ name = metric.symbol, w = 16, h = 16, color = "secondaryForeground" },
        look.text{ text = metric.title, size = 13, grow = 1 } }
    if metric.temperatureText then
        title[#title + 1] = look.text{ text = metric.temperatureText, size = 12,
            color = metric.hot and "error" or "secondaryForeground" }
    end
    title[#title + 1] = look.text{ text = metric.percent, size = 13, weight = "medium" }
    return ui.column{ w = inner, gap = 6, center = false,
        ui.row(title),
        ui.progress{ value = metric.value or 0, w = inner, h = 4, radius = 2, fill = TRACK,
            color = if metric.warn or metric.hot then "warning" else "accent" },
        look.text{ text = metric.detail, size = 11, color = "secondaryForeground", maxWidth = inner, lines = 2 } }
end

local function metrics(m, width: number, inner: number)
    local group = { w = width, gap = 14 }
    for _, metric in m.metrics do
        group[#group + 1] = meter(metric, inner)
    end
    return look.group(group)
end

local function homelab(ctx: Context, width: number, inner: number)
    local host = homelabHost(ctx)
    if not host then return nil end
    local remote = ctx.data.homelab
    local group = { w = width, gap = 8,
        ui.row{ w = inner, gap = 8,
            look.glyph{ name = "server.rack", w = 16, h = 16, color = "secondaryForeground" },
            look.text{ text = omniwm.l10n("Homelab"), size = 13, weight = "semibold", grow = 1 },
            look.text{ text = host, size = 12, color = "secondaryForeground", maxWidth = inner / 2 } } }
    if not remote or remote.status ~= "available" then
        group[#group + 1] = look.text{
            text = if remote and remote.status == "unavailable" then omniwm.l10n("Unable to read SSH stats")
                else omniwm.l10n("Connecting via SSH…"),
            size = 12, color = "secondaryForeground", maxWidth = inner }
        return look.group(group)
    end

    local function reading(value: number?, temperature: number?): string
        local percent = value and ctx.format.percent(value)
        if temperature then
            local degrees = ctx.format.number(temperature, 0) .. "°C"
            return if percent then percent .. " · " .. degrees else degrees
        end
        return percent or omniwm.l10n("Unavailable")
    end

    local cpu = line("cpu", omniwm.l10n("CPU"), reading(remote.cpu, remote.cpuTemperature), inner)
    if remote.sustainedCPUSeconds then
        group[#group + 1] = ui.column{ w = inner, gap = 2, center = false,
            cpu,
            look.text{ text = omniwm.l10n("%@ sustained", uptime(remote.sustainedCPUSeconds)),
                size = 11, color = "secondaryForeground" } }
    else
        group[#group + 1] = cpu
    end
    if remote.gpu or remote.gpuTemperature then
        group[#group + 1] = line("cube", omniwm.l10n("GPU"), reading(remote.gpu, remote.gpuTemperature), inner)
    end
    group[#group + 1] = line("memorychip", omniwm.l10n("Memory"), reading(remote.memory), inner)
    group[#group + 1] = line("internaldrive", omniwm.l10n("Disk"), reading(remote.disk), inner)
    local pressure = remote.thermalPressure
    local pressureText = if pressure == "nominal" then omniwm.l10n("Normal")
        elseif pressure == "fair" then omniwm.l10n("Fair")
        elseif pressure == "serious" then omniwm.l10n("Serious")
        elseif pressure == "critical" then omniwm.l10n("Critical")
        else omniwm.l10n("Unavailable")
    group[#group + 1] = line("thermometer", omniwm.l10n("Thermal Pressure"), pressureText, inner)
    return look.group(group)
end

local function network(m, width: number, inner: number)
    local graph = { w = inner, h = GRAPH }
    if m.network.graph then
        local down, up = m.network.graph(inner, GRAPH)
        graph[#graph + 1] = ui.path{ d = up, w = inner, h = GRAPH, border = "secondaryForeground", borderWidth = 1.5 }
        graph[#graph + 1] = ui.path{ d = down, w = inner, h = GRAPH, border = "accent", borderWidth = 1.5 }
    else
        graph[#graph + 1] = look.text{ text = omniwm.l10n("Collecting data…"), size = 11, color = "secondaryForeground" }
    end
    return look.group{ w = width, gap = 8,
        ui.row{ w = inner, gap = 8,
            look.glyph{ name = "network", w = 16, h = 16, color = "secondaryForeground" },
            look.text{ text = omniwm.l10n("Network"), size = 13, weight = "semibold", grow = 1 } },
        ui.stack(graph),
        line("arrow.down", omniwm.l10n("Download"), m.network.down, inner),
        line("arrow.up", omniwm.l10n("Upload"), m.network.up, inner),
        line("arrow.up.arrow.down", omniwm.l10n("Total"), m.network.total, inner) }
end

local function battery(m, width: number, inner: number)
    local level = m.battery
    return look.group{ w = width, gap = 6,
        ui.row{ w = inner, gap = 8,
            look.glyph{ name = level.symbol, w = 16, h = 16,
                color = "secondaryForeground" },
            look.text{ text = omniwm.l10n("Battery"), size = 13, grow = 1 },
            look.text{ text = level.percent, size = 13, weight = "medium" } },
        ui.progress{ value = level.level, w = inner, h = 4, radius = 2, fill = TRACK,
            color = if level.low then "warning" else "accent" },
        look.text{ text = level.status, size = 11, color = "secondaryForeground", maxWidth = inner } }
end

local function details(m, width: number, inner: number)
    if not m.host then
        return look.group{ w = width,
            look.text{ text = omniwm.l10n("Loading…"), size = 13, color = "secondaryForeground" } }
    end
    local group = { w = width, gap = 4,
        look.text{ text = m.host.model, size = 13, maxWidth = inner },
        look.text{ text = m.host.os, size = 12, color = "secondaryForeground", maxWidth = inner } }
    for _, display in m.displays do
        group[#group + 1] = look.text{ text = display, size = 11, color = "secondaryForeground", maxWidth = inner }
    end
    return look.group(group)
end

local SECTIONS = {
    { "header", header },
    { "metrics", metrics },
    { "network", network },
    { "battery", battery },
    { "details", details },
}

function popout(ctx: Context)
    local m = model(ctx)
    local width = look.systemStatsWidth and look.systemStatsWidth(ctx, m) or look.panelWidth("system-stats")
    local inner = width - 24
    local props = { w = width + 32, pad = 16, gap = 12, scroll = true }
    for _, section in SECTIONS do
        local kind, default = section[1], section[2]
        if kind ~= "battery" or m.battery then
            local custom = if look.systemStatsSection then look.systemStatsSection(ctx, kind, m, width) else nil
            if custom == nil then
                props[#props + 1] = default(m, width, inner)
            elseif custom then
                props[#props + 1] = custom
            end
            if kind == "metrics" then
                local remote = homelab(ctx, width, inner)
                if remote then
                    props[#props + 1] = remote
                end
            end
        end
    end
    return if look.systemStatsPanel then look.systemStatsPanel(ctx, props, m) else look.panel(ctx, props)
end
