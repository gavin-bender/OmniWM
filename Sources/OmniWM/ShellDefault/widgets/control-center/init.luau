-- SPDX-License-Identifier: GPL-2.0-only
-- Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

local look = require("../lib/look")
local audio = require("../lib/audio")
local media = require("../lib/media")
local calendar = require("../lib/calendar")
local weather = require("../lib/weather")
local wifi = require("../lib/wifi")
local bluetooth = require("../lib/bluetooth")
local battery = require("../lib/battery")
local stats = require("../lib/stats")

local CONTENT = look.panelWidth("control-center")
local INNER = CONTENT - 24
local TABS = {
    { id = "overview", symbol = "square.grid.2x2", label = "Control Center" },
    { id = "audio", symbol = "speaker.wave.2.fill", label = "Audio" },
    { id = "displays", symbol = "display", label = "Displays" },
    { id = "media", symbol = "music.note", label = "Media" },
    { id = "calendar", symbol = "calendar", label = "Calendar" },
    { id = "weather", symbol = "cloud.sun.fill", label = "Weather" },
    { id = "system", symbol = "gauge.with.needle", label = "System" },
}
local GAUGES = {
    { key = "cpu", label = "CPU" },
    { key = "gpu", label = "GPU" },
    { key = "memory", label = "Memory" },
    { key = "disk", label = "Disk" },
}

local function card(props)
    props.w = CONTENT
    return look.group(props)
end

local function brightnessSlider(ctx, display)
    local id = display.id or "main"
    local drag = ctx.state.brightnessDrag
    local level = if drag and drag.id == id then drag.level else display.value / 100
    local command = if display.id then "brightness display " .. display.id else "brightness"
    return ui.row{ w = INNER, gap = 8,
        look.glyph{ name = "sun.max", w = 18, h = 18 },
        ui.slider{ key = "display-brightness-" .. id, value = level, w = INNER - 76, h = 16,
            color = "accent", help = display.name, onChange = function(owner, event)
                local value = event.value and math.clamp(event.value, 0, 1)
                if event.phase == "ended" or event.phase == "cancelled" then
                    owner.state.brightnessDrag = nil
                    if event.phase == "ended" and value then
                        omniwm.run(string.format("%s set %d", command, math.round(value * 100)))
                    end
                elseif value then
                    owner.state.brightnessDrag = { id = id, level = value }
                end
            end },
        look.text{ text = ctx.format.percent(level), size = 12, w = 42, reserve = ctx.format.percent(1) } }
end

local function brightnessCard(ctx, unavailable: string)
    local brightness = ctx.data.brightness
    local displays = brightness and brightness.displays or {}
    if brightness and brightness.available and not brightness.mainDisplayId then
        displays = table.clone(displays)
        table.insert(displays, 1, { name = "Main Display", value = brightness.value, available = true })
    end
    local rows = { w = INNER, gap = 8, center = false }
    for _, display in displays do
        local control = if display.available then brightnessSlider(ctx, display) else
            look.text{ text = unavailable, size = 13, color = "secondaryForeground" }
        rows[#rows + 1] = ui.column{ w = INNER, gap = 4, center = false,
            look.text{ text = display.name, size = 13, maxWidth = INNER }, control }
    end
    if #displays == 0 then
        rows[#rows + 1] = look.text{ text = unavailable, size = 13, color = "secondaryForeground" }
    elseif #displays > 5 then
        rows.h = 240
        rows.scroll = true
    end
    return card{ look.heading("Brightness"), ui.column(rows) }
end

local function desktopScaleCard(ctx, scale)
    local presets = scale.presets
    local last = #presets - 1
    local largest = presets[#presets]
    local draft = ctx.state.desktopScaleDrag or ctx.state.desktopScaleDraft
    local selected = if draft and draft.base == scale.preset and not scale.changing then draft.value else scale.preset
    local index = table.find(presets, selected) or last
    local canApply = not scale.changing and selected ~= scale.preset
    local function clearDraft(owner)
        owner.state.desktopScaleDrag = nil
        owner.state.desktopScaleDraft = nil
    end
    local rows = { look.heading("Desktop Scale"),
        ui.row{ w = INNER, gap = 8,
            look.text{ text = tostring(presets[1]) .. "%", w = 34, size = 11, color = "secondaryForeground" },
            ui.slider{ key = "desktop-scale", value = (math.min(index, last) - 1) / (last - 1),
                w = INNER - 84, h = 20, color = "accent", help = "Desktop scale",
                onChange = if scale.changing then nil else function(owner, event)
                    if event.phase == "cancelled" then
                        owner.state.desktopScaleDrag = nil
                    elseif event.value then
                        local step = 1 + math.round(math.clamp(event.value, 0, 1) * (last - 1))
                        local choice = { base = scale.preset, value = presets[step] }
                        if event.phase == "ended" or not event.phase then
                            owner.state.desktopScaleDrag = nil
                            owner.state.desktopScaleDraft = choice
                        else
                            owner.state.desktopScaleDrag = choice
                        end
                    end
                end },
            look.text{ text = tostring(presets[last]) .. "%", w = 34, size = 11, color = "secondaryForeground" } },
        ui.row{ w = INNER, gap = 6,
            look.text{ text = tostring(selected) .. "%", size = 13, weight = "semibold", grow = 1 },
            ui.stack{ w = 56, h = 28, radius = look.radius(7), help = "Select " .. tostring(largest) .. "%",
                fill = if selected == largest then "accent/0.18" else "foreground/0.06",
                hover = if not scale.changing then look.hover else nil,
                onClick = if scale.changing then nil else function(owner)
                    owner.state.desktopScaleDrag = nil
                    owner.state.desktopScaleDraft = { base = scale.preset, value = largest }
                end,
                look.text{ text = tostring(largest) .. "%", size = 12 } },
            ui.stack{ w = 64, h = 28, radius = look.radius(7), help = "Apply desktop scale",
                fill = if canApply then "accent/0.18" else "foreground/0.06",
                hover = if canApply then look.hover else nil,
                onClick = if canApply then function(owner)
                    clearDraft(owner)
                    omniwm.run("desktop-scale " .. tostring(selected))
                end else nil,
                look.text{ text = "Apply", size = 12, weight = "semibold",
                    color = if canApply then "accent" else "secondaryForeground" } } } }
    if scale.changing then
        rows[#rows + 1] = look.text{ text = "Changing display scale…", size = 12, color = "secondaryForeground" }
    elseif scale.canRestore then
        rows[#rows + 1] = ui.row{ w = INNER, h = 27, gap = 8, radius = look.radius(6), help = "Restore Native Display",
            hover = look.hover, onClick = function(owner)
                clearDraft(owner)
                omniwm.run("desktop-scale restore")
            end,
            look.glyph{ name = "arrow.uturn.backward", w = 16, h = 16, size = 12, color = "secondaryForeground" },
            look.text{ text = "Restore Native Display", size = 12 } }
    end
    if scale.message then
        rows[#rows + 1] = look.text{ text = scale.message, size = 12, maxWidth = INNER, wrap = true,
            color = "secondaryForeground" }
    end
    return card(rows)
end

local function displaysTab(ctx)
    local unavailable = "Unavailable"
    local nightShift = ctx.data.nightShift
    local available = nightShift and nightShift.available
    local enabled = available and nightShift.enabled
    local nightShiftStatus = if not available then unavailable elseif enabled then "On" else "Off"
    local rows = { w = CONTENT, gap = 8, center = false, brightnessCard(ctx, unavailable) }
    local desktopScale = ctx.data.desktopScale
    if desktopScale then rows[#rows + 1] = desktopScaleCard(ctx, desktopScale) end
    rows[#rows + 1] = card{ hover = if available then look.hover else nil,
            onClick = if not available then nil elseif enabled then "night-shift off" else "night-shift on",
            ui.row{ w = INNER, gap = 8,
                look.glyph{ name = "sun.horizon", w = 22, h = 16,
                    color = if enabled then "accent" else "secondaryForeground" },
                look.text{ text = "Night Shift", size = 13, grow = 1 },
                look.text{ text = nightShiftStatus, size = 13, color = "secondaryForeground" } } }
    rows[#rows + 1] = card{ hover = look.hover, onClick = "brightness settings",
            ui.row{ w = INNER, gap = 8,
                look.glyph{ name = "display", w = 22, h = 16 },
                look.text{ text = "Displays Settings…", size = 13, grow = 1 },
                look.glyph{ name = "chevron.right", w = 10, h = 10, color = "secondaryForeground" } } }
    return ui.column(rows)
end

local function gauge(label: string, row)
    local width = (INNER - 36) / 4
    return ui.column{ w = width, gap = 6,
        look.text{ text = if row then row.text else "—", size = 17, weight = "medium" },
        ui.progress{ value = (row and row.value or 0) / 100, w = width, h = 4, radius = 2, fill = "foreground/0.08",
            color = if row and row.hot then "warning" else "accent" },
        look.text{ text = label, size = 11, color = "secondaryForeground" } }
end

local function systemTab(ctx)
    local rows = {}
    for _, row in stats.model(ctx).rows do
        rows[row.key] = row
    end
    local gauges = { w = INNER, gap = 12 }
    for _, entry in GAUGES do
        gauges[#gauges + 1] = gauge(entry.label, rows[entry.key])
    end
    local sections = { gap = 8, card{ ui.row(gauges) } }
    local facts = { gap = 6 }
    local system = ctx.data.system
    if system then
        facts[#facts + 1] = ui.row{ w = INNER, gap = 10,
            look.glyph{ name = "applelogo", w = 18, h = 18 },
            ui.column{ gap = 1, center = false,
                look.text{ text = system.host.name, size = 13, weight = "semibold", maxWidth = INNER - 30 },
                look.text{ text = system.host.chip .. " · " .. system.host.os, size = 11,
                    color = "secondaryForeground", maxWidth = INNER - 30 } } }
    end
    if rows.down then
        facts[#facts + 1] = ui.row{ w = INNER, gap = 6,
            look.glyph{ name = "arrow.down", w = 12, h = 12, color = "secondaryForeground" },
            look.text{ text = rows.down.text, style = "mono", size = 11, reserve = "000.0 MB/s" },
            ui.box{ grow = 1 },
            look.glyph{ name = "arrow.up", w = 12, h = 12, color = "secondaryForeground" },
            look.text{ text = rows.up.text, style = "mono", size = 11, reserve = "000.0 MB/s" } }
    end
    if #facts > 0 then
        sections[#sections + 1] = card(facts)
    end
    return ui.column(sections)
end

local function connection(name: string, text: string, glyph, command: string)
    local width = (CONTENT - 12) / 2
    return look.group{ w = width, gap = 6, hover = look.hover, onClick = command,
        ui.row{ gap = 6,
            glyph,
            look.text{ text = name, size = 13, weight = "semibold" } },
        look.text{ text = text, size = 11, color = "secondaryForeground", maxWidth = width - 24 } }
end

local function overview(ctx)
    local network = wifi.model(ctx)
    local radio = bluetooth.state(ctx)
    local wired = network ~= nil and network.wired
    local wireless = if not network then "Unavailable"
        elseif wired then "Connected"
        else network.power and network.ssid or network.connectionStatus
    local devices = if not radio then "Unavailable"
        elseif not radio.granted then "Allow Access"
        elseif not radio.power then "Off"
        elseif radio.connected > 0 then tostring(radio.connected) .. " · " .. "Connected"
        else "On"
    local rows = { w = CONTENT, gap = 12, center = false,
        ui.row{ gap = 12,
            connection(if wired then "Ethernet" else "Wi-Fi", wireless,
                look.glyph{ name = if wired then "network" elseif network then (wifi.symbol(network) or "wifi") else "wifi.slash",
                    w = 16, h = 16,
                    color = if wired or network and network.connected then "accent" else "secondaryForeground" },
                wifi.settings),
            connection("Bluetooth", devices,
                bluetooth.rune(16, if radio and radio.power then "accent" else "secondaryForeground"),
                if radio and not radio.granted then "bluetooth authorize" else "bluetooth settings") },
        audio.level(ctx, CONTENT),
        media.content(ctx, true, CONTENT) }
    local dark = ctx.data.appearance == "dark"
    rows[#rows + 1] = ui.row{ w = CONTENT, gap = 6,
        look.group{ w = CONTENT - 42, hover = look.hover, onClick = "appearance toggle",
            ui.row{ w = INNER - 42, gap = 8,
                look.glyph{ name = if dark then "moon.fill" else "sun.max.fill", w = 22, h = 16,
                    color = if dark then "accent" else "secondaryForeground" },
                look.text{ text = "Dark Mode", size = 13, grow = 1 },
                look.text{ text = if dark then "On" else "Off", size = 13,
                    color = "secondaryForeground" } } },
        look.button("chevron.right", "appearance settings",
            { w = 36, h = 36, help = "Appearance Settings…" }) }
    local logoLight = ctx.data.logoLight
    if logoLight ~= nil then
        rows[#rows + 1] = card{ hover = look.hover, onClick = "logo-light toggle",
            ui.row{ w = INNER, gap = 8,
                look.glyph{ name = "applelogo", w = 22, h = 16,
                    color = if logoLight then "accent" else "secondaryForeground" },
                look.text{ text = "Apple Logo Light", size = 13, grow = 1 },
                look.text{ text = if logoLight then "On" else "Off", size = 13,
                    color = "secondaryForeground" } } }
    end
    local charge = battery.model(ctx)
    if charge then
        rows[#rows + 1] = card{ hover = look.hover, onClick = charge.settings,
            ui.row{ w = INNER, gap = 8,
                look.glyph{ name = charge.symbol, w = 22, h = 16 },
                look.text{ text = "Battery", size = 13, grow = 1 },
                look.text{ text = charge.percent, size = 13 },
                look.glyph{ name = "chevron.right", w = 10, h = 10, color = "secondaryForeground" } },
            look.text{ text = charge.status, size = 11, color = "secondaryForeground" } }
    end
    return ui.column(rows)
end

local SECTIONS = {
    overview = overview,
    audio = function(ctx)
        return audio.content(ctx, CONTENT)
    end,
    displays = displaysTab,
    media = function(ctx)
        return media.content(ctx, false, CONTENT)
    end,
    calendar = function(ctx)
        return calendar.content(ctx, CONTENT)
    end,
    weather = function(ctx)
        return weather.content(ctx, true, CONTENT)
    end,
    system = systemTab,
}

local function selected(ctx): string
    local tab = ctx.state.tab or (ctx.data.settings or {}).tab
    return if SECTIONS[tab] then tab else "overview"
end

function render(ctx: Context)
    local state = { symbol = "switch.2" }
    local behaviour = { onClick = ui.popout, help = "Control Center" }
    local button = look.controlCenterBar and look.controlCenterBar(ctx, state)
    if not button then
        local props = table.clone(behaviour)
        props[1] = look.barGlyph(ctx, { name = state.symbol, size = 14 * look.scale(ctx) })
        button = look.bar(ctx, props)
    end
    for key, value in behaviour do
        button[key] = value
    end
    return button
end

function popout(ctx: Context)
    local current = selected(ctx)
    local tabs = { w = CONTENT, gap = 4 }
    local buttonWidth = (CONTENT - tabs.gap * #TABS) / (#TABS + 1)
    local title = "Control Center"
    for _, tab in TABS do
        local active = tab.id == current
        if active then
            title = tab.label
        end
        tabs[#tabs + 1] = look.button(tab.symbol, function(state)
            state.state.tab = tab.id
        end, { w = buttonWidth, h = 30, help = tab.label, fill = if active then "foreground/0.10" else nil })
    end
    tabs[#tabs + 1] = look.button("macwindow", "menu-bar show",
        { w = buttonWidth, h = 30, help = "Menu Bar Apps" })
    local props = { w = CONTENT + 28, look.heading(title), ui.row(tabs), SECTIONS[current](ctx) }
    return look.controlCenterPanel and look.controlCenterPanel(ctx, props) or look.panel(ctx, props)
end
