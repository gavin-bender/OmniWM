-- SPDX-License-Identifier: GPL-2.0-only
-- Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM
interval = 1

local look = require("../lib/look")
local stats = require("../lib/stats")
local notion = require("@self/notion")
local timer = require("@self/timer")
local mailbox = "com.getinboxzero.desktop"
local motion = { duration = 0.24, curve = "easeInOut" }
local appear = { opacity = 0, scale = 0.97, dy = 3, animate = 0.20 }
local exit = { opacity = 0, scale = 0.97, dy = -2, animate = 0.14 }

local function animated(key, element)
    element.key, element.animate, element.appear, element.exit = key, motion, appear, exit
    return element
end

local function button(key, title, action, width, selected)
    return animated(key, ui.stack{ w = width, h = 27, radius = 9, hover = look.hover,
        fill = if selected then "accent" else "surface", onClick = action, help = title,
        animated(title, look.text{ text = title, size = 12, color = if selected then "accentForeground" else "foreground" }) })
end

local function totals(rows)
    local done = 0
    for _, task in rows or {} do if task.checked then done += 1 end end
    return done, if rows then #rows else 0
end

local function clock(seconds)
    return string.format("%d:%02d", seconds // 60, seconds % 60)
end

local function emailProgress(ctx, timestamp)
    local badge = ctx.select("badges", mailbox)
    local unread = if badge == "" then 0
        elseif type(badge) == "string" and #badge <= 9 and string.match(badge, "^%d+$") then tonumber(badge) else nil
    if not unread then return nil, nil end

    local today = os.date("%Y-%m-%d", timestamp or os.time())
    local saved = omniwm.store.get("emailProgress")
    local sameDay = saved and saved.day == today
    -- The Dock gives us unread totals, so each observed drop counts toward today's progress.
    local done = if sameDay then saved.done + math.max(0, saved.unread - unread) else 0
    if not sameDay or saved.unread ~= unread then
        omniwm.store.set("emailProgress", { day = today, unread = unread, done = done })
    end
    return unread, done
end

function trigger(ctx, event)
    if event.source == "host" and event.name == "reloaded" then
        timer.restore(ctx)
        notion.start(ctx)
    elseif event.name == "phoneReminderError" then
        timer.phoneError = event.value
    elseif event.name == "refresh" then
        notion.refresh(ctx)
    elseif event.name == "status" then
        local rows, message = notion.snapshot(ctx)
        local done, count = totals(rows)
        omniwm.log("Productivity sync", message or string.format("%d of %d done", done, count))
    end
end

local function roundDots(round, scale)
    local dots = { gap = 3 * scale, help = omniwm.l10n("Round %lld of 4", round) }
    for index = 1, 4 do
        local current = index == round
        table.insert(dots, ui.box{ w = (if current then 7 else 3) * scale, h = 3 * scale,
            radius = 1.5 * scale, fill = if current then "accent" else "secondaryForeground/0.45" })
    end
    return ui.row(dots)
end

function render(ctx)
    emailProgress(ctx)
    local rows = notion.snapshot(ctx)
    local done, count = totals(rows)
    local record, seconds = timer.read(ctx)
    local scale = look.scale(ctx)
    local complete = count > 0 and done == count
    local check = if complete then animated("complete", look.glyph{ name = "checkmark", size = 9 * scale, color = "accent" }) else nil
    local props = { key = "productivity", animate = motion, help = omniwm.l10n("Productivity"), onClick = ui.popout,
        if rows then animated("progress", stats.gauge(if count > 0 then 100 * done / count else 0, 15 * scale, "accent", check))
        else animated("checklist", look.glyph{ name = "checklist", size = 15 * scale }) }
    if record.ready then
        local nextPhase = if record.phase == "Focus" then omniwm.l10n("Start focus session")
            elseif record.phase == "Long break" then omniwm.l10n("Start long break") else omniwm.l10n("Start break")
        props.onClick, props.help = timer.startNext, nextPhase
        table.insert(props, look.glyph{ name = "play.fill", size = 12 * scale })
        if not ctx.data.bar.style.vertical then
            table.insert(props, look.text{ text = nextPhase, size = 13 * scale })
        end
    elseif not ctx.data.bar.style.vertical then
        if rows and not complete then table.insert(props, animated("tasks", look.text{ text = done .. "/" .. count, size = 13 * scale })) end
        if record.deadline or record.remaining then
            if record.mode == "Pomodoro" and record.phase ~= "Focus" then
                table.insert(props, animated("break", look.glyph{ name = "cup.and.saucer", size = 12 * scale }))
            end
            local pomo = record.mode == "Pomodoro"
            local countdown = look.text{ text = clock(seconds), reserve = if pomo then "25:00" else "180:00",
                size = 12 * scale, style = "mono" }
            table.insert(props, animated("countdown", if pomo then ui.column{ center = true, gap = 2 * scale,
                countdown, roundDots(record.round, scale) } else countdown))
            if record.remaining then table.insert(props, animated("paused", look.glyph{ name = "pause.fill", size = 10 * scale })) end
        end
    end
    return look.bar(ctx, props)
end

local function progressBar(done, count)
    return animated("progress", ui.stack{ w = 284, h = 4, radius = 2, fill = "border",
        if done > 0 then ui.box{ align = "leading", w = 284 * done / count, h = 4, radius = 2,
            fill = "accent", animate = motion } else nil })
end

local function checkbox(checked)
    return animated(tostring(checked), look.glyph{ name = if checked then "checkmark.square.fill" else "square",
        color = if checked then "accent" else "secondaryForeground", size = 14 })
end

local function refreshButton(help, action)
    return ui.box{ pad = 4, radius = 5, hover = look.hover, help = help, onClick = action,
        look.glyph{ name = "arrow.clockwise", size = 12 } }
end

local function tasks(ctx)
    local rows, message, busy, destination = notion.snapshot(ctx)
    local done, count = totals(rows)
    local list = { gap = 4, center = false,
        ui.row{ w = 284, gap = 8, look.text{ text = omniwm.l10n("Today in Notion"), size = 14, weight = "semibold" },
            ui.box{ grow = 1 }, rows and look.text{ text = omniwm.l10n("%lld of %lld done", done, count), size = 11 } or ui.box{ w = 0 },
            refreshButton(omniwm.l10n("Refresh checklist"), notion.refresh) } }
    if count > 0 then
        table.insert(list, progressBar(done, count))
        local pages = math.ceil(count / 5)
        local page = math.clamp(ctx.state.taskPage or 1, 1, pages)
        for index = 5 * page - 4, math.min(5 * page, count) do
            local task = rows[index]
            table.insert(list, animated(task.id, ui.row{ gap = 7, h = 22, hover = look.hover, radius = 4,
                help = task.title, opacity = if busy then 0.65 else 1,
                onClick = function(next) notion.toggle(next, task) end,
                checkbox(task.checked),
                look.text{ text = task.title, maxWidth = 254, size = 13, role = if task.checked then "secondary" else nil } }))
        end
        if pages > 1 then
            table.insert(list, animated("pages", ui.row{ gap = 8,
                button("prev", "‹", function(next) next.state.taskPage = math.max(1, page - 1) end, 30),
                look.text{ text = page .. " / " .. pages, size = 11 },
                button("next", "›", function(next) next.state.taskPage = math.min(pages, page + 1) end, 30) }))
        end
    elseif rows and not message then
        message, destination = omniwm.l10n("No checkboxes on this page."), "widget"
    end
    if message then table.insert(list, animated(message, look.text{ text = message, size = 12, role = "secondary", maxWidth = 284, lines = 2 })) end
    if destination == "notion" then
        table.insert(list, button("open-notion", omniwm.l10n("Open in Notion"), notion.openPage, 140))
    elseif destination == "permissions" then
        table.insert(list, button("open-permissions", omniwm.l10n("Network & Permissions"), "shell settings permissions", 170))
    elseif destination then
        table.insert(list, button("open-settings", omniwm.l10n("Notion Settings"), "shell settings widget", 140))
    end
    return animated("notion", ui.column(list))
end

local function roundSelector(phase)
    local function arrow(key, symbol, help, step)
        return ui.stack{ key = key, w = 27, h = 27, radius = 9, fill = "surface", hover = look.hover,
            help = help, onClick = function() timer.stepRound(step) end, look.glyph{ name = symbol, size = 12 } }
    end
    return ui.row{ w = 284, gap = 6,
        arrow("previous-round", "chevron.left", omniwm.l10n("Previous round"), -1),
        ui.box{ grow = 1 }, look.text{ text = phase, size = 11, role = "secondary" }, ui.box{ grow = 1 },
        arrow("next-round", "chevron.right", omniwm.l10n("Next round"), 1) }
end

local function clearDurationDraft(ctx)
    ctx.state.timerMinutes = nil
    ctx.state.timerMinutesError = nil
end

local function parseMinutes(text)
    return text and tonumber(string.match(text, "^%s*(%d+)%s*$") or "")
end

local function countdownEditor(ctx, record, label)
    local current = tostring(timer.minutes(ctx))
    local revision = ctx.state.timerMinutesRevision or 0
    local function refreshField(next)
        clearDurationDraft(next)
        -- Replace the field so an active AppKit editor releases its draft.
        next.state.timerMinutesRevision = (next.state.timerMinutesRevision or 0) + 1
    end
    local function commit(next, draft)
        if not timer.canEditMinutes() then return false end
        if draft ~= nil and draft ~= tostring(timer.minutes(next)) then
            local minutes = parseMinutes(draft)
            if not minutes or not timer.setMinutes(minutes) then
                next.state.timerMinutes = draft
                next.state.timerMinutesError = true
                return false
            end
        end
        clearDurationDraft(next)
        return true
    end
    local function arrow(key, symbol, help, step)
        return ui.stack{ key = key, w = 22, h = 17, radius = 4, hover = look.hover, help = help,
            onClick = function(next)
                if timer.stepMinutes(next, parseMinutes(next.state.timerMinutes), step) then refreshField(next) end
            end, look.glyph{ name = symbol, size = 9, weight = "semibold" } }
    end
    return ui.column{ key = "countdown-editor", gap = 4, center = false,
        ui.row{ w = 284, gap = 6,
            ui.input{ key = "duration-minutes-" .. revision, text = ctx.state.timerMinutes or current, w = 74, h = 36,
                maxLength = 12, size = 26, style = "mono", weight = "medium", radius = 7, fill = "surface",
                color = "foreground", help = omniwm.l10n("Duration (minutes)"),
                onChange = function(next, event)
                    if not timer.canEditMinutes() or (next.state.timerMinutesRevision or 0) ~= revision then return end
                    next.state.timerMinutes = event.text
                    next.state.timerMinutesError = nil
                end,
                onCommit = function(next, event) commit(next, event.text) end, onCancel = clearDurationDraft },
            ui.column{ key = "duration-stepper", gap = 1, radius = 6, fill = "surface",
                arrow("increase-duration", "chevron.up", omniwm.l10n("Increase duration"), 1),
                arrow("decrease-duration", "chevron.down", omniwm.l10n("Decrease duration"), -1) },
            look.text{ text = omniwm.l10n("min"), size = 12, role = "secondary" },
            ui.box{ grow = 1 },
            if record.minutes then ui.stack{ key = "default-duration", w = 24, h = 26, radius = 6, hover = look.hover,
                help = omniwm.l10n("Use default duration"),
                onClick = function(next)
                    if timer.setMinutes(nil) then refreshField(next) end
                end, look.glyph{ name = "arrow.counterclockwise", size = 12, color = "secondaryForeground" } }
            else ui.box{ w = 24 },
            button("action", label, function(next)
                if commit(next, next.state.timerMinutes) then timer.toggle(next) end
            end, 72, true) },
        if ctx.state.timerMinutesError then look.text{ text = omniwm.l10n("Enter a whole number from 1 to 180."),
            size = 11, color = "error", maxWidth = 284, lines = 2 } else nil }
end

local function timerControls(ctx)
    local record, seconds = timer.read(ctx)
    local pomo = record.mode == "Pomodoro"
    local label = if record.deadline then omniwm.l10n("Pause") elseif record.remaining then omniwm.l10n("Resume") else omniwm.l10n("Start")
    local canCancel = timer.canCancel()
    local phaseName = if record.phase == "Focus" then omniwm.l10n("Focus") elseif record.phase == "Break" then omniwm.l10n("Break") else omniwm.l10n("Long break")
    local phase = if pomo then omniwm.l10n("%@ · Round %lld of 4", phaseName, record.round)
        elseif record.done then omniwm.l10n("Timer complete") else omniwm.l10n("Countdown")
    return animated("timer", ui.column{ gap = 7, center = false,
        ui.row{ gap = 4, button("pomodoro", omniwm.l10n("Pomodoro"), function(next)
            clearDurationDraft(next)
            timer.mode("Pomodoro")
        end, 140, pomo),
            button("standard", omniwm.l10n("Timer"), function() timer.mode("Timer") end, 140, not pomo) },
        if pomo then roundSelector(phase) else animated(phase, look.text{ text = phase, size = 11, role = "secondary" }),
        if timer.canEditMinutes() then countdownEditor(ctx, record, label) else ui.row{ w = 284, gap = 4,
            look.text{ text = clock(seconds), size = if canCancel and seconds >= 6000 then 32 else 36,
                style = "mono", weight = "medium" },
            ui.box{ grow = 1 }, button("action", label, timer.toggle, 72, true),
            if canCancel then button("cancel", omniwm.l10n("Cancel"), timer.cancel, 72) else nil },
        if pomo then look.text{ text = omniwm.l10n("Completed Pomodoros · %lld", record.completedPomodoros),
            size = 12, role = "secondary" } else nil,
        if pomo then ui.row{ w = 284, h = 26, gap = 7, radius = 6, hover = look.hover,
            onClick = timer.togglePhone, help = omniwm.l10n("Ping my iPhone"),
            look.glyph{ name = if record.ping ~= false then "checkmark.square.fill" else "square",
                color = if record.ping ~= false then "accent" else "secondaryForeground", size = 14 },
            look.text{ text = omniwm.l10n("Ping my iPhone"), size = 12 } } else nil,
        if timer.phoneError then look.text{ text = timer.phoneError, size = 11, color = "error", maxWidth = 284, lines = 3 } else nil })
end

local function radio(ctx)
    local playingStation = string.lower(ctx.select("media", "bundle") or "") == "com.sertacozercan.kaset"
        and string.find(string.lower(ctx.select("media", "title") or ""), "lofi hip hop radio", 1, true) ~= nil
    local pause = playingStation and ctx.select("media", "playing") == true
    local function play(next)
        next.state.radioError = nil
        if playingStation then omniwm.run("media toggle"); return end
        local handle = omniwm.open("kaset://play?v=rFZHOHl-L8A", function(result)
            if not result.ok then next.state.radioError = omniwm.l10n("Couldn’t open Kaset.") end
        end)
        if not handle then next.state.radioError = omniwm.l10n("Couldn’t open Kaset.") end
    end
    local station = animated("radio", ui.row{ w = 284, gap = 9, pad = 8, radius = 10, fill = "surface", onClick = play,
        look.glyph{ name = "radio", size = 16 }, ui.column{ gap = 2, center = false,
            look.text{ text = omniwm.l10n("Lofi hip hop radio"), size = 13, weight = "medium" },
            look.text{ text = ctx.state.radioError or "Kaset", size = 11, color = if ctx.state.radioError then "error" else "secondaryForeground" } },
        ui.box{ grow = 1 }, animated(if pause then "pause" else "play", look.glyph{ name = if pause then "pause.fill" else "play.fill", size = 13 }) })
    if ctx.state.radioError then
        return ui.column{ gap = 4, center = false, station,
            button("kaset-applications", omniwm.l10n("Open Applications"), "shell settings applications", 150) }
    end
    return station
end

local function email(ctx)
    local unread, done = emailProgress(ctx, ctx.data.seconds)
    local known = unread ~= nil
    local open = omniwm.l10n("Open Mail Client")
    local status = if known then omniwm.l10n("%lld / %lld done", done, done + unread)
        else omniwm.l10n("Unread count unavailable")
    local rows = { gap = 4, center = false,
        ui.row{ w = 284, gap = 8,
            look.text{ text = omniwm.l10n("Today’s Emails"), size = 14, weight = "semibold" },
            ui.box{ grow = 1 }, look.text{ text = status, size = 11 },
            refreshButton(omniwm.l10n("Refresh email count"), "badges refresh") } }
    if known then table.insert(rows, progressBar(done, done + unread)) end
    table.insert(rows, ui.row{ w = 284, gap = 7, h = 22, hover = look.hover, radius = 4, help = open,
        onClick = "notifications open " .. mailbox, checkbox(unread == 0), look.text{ text = open, size = 13 },
        ui.box{ grow = 1 },
        if known then look.text{ text = omniwm.l10n("%lld unread", unread), size = 11, role = "secondary" } else nil })
    return animated("email", ui.column(rows))
end

function popout(ctx)
    return animated("panel", look.panel(ctx, { w = 318, pad = 17, gap = 12, fill = "background/0.90", enter = { opacity = 0, dy = -4, scale = 0.98 },
        animated("title", look.heading(omniwm.l10n("Productivity"))), email(ctx), tasks(ctx), timerControls(ctx), radio(ctx) }))
end
