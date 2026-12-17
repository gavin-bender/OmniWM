-- SPDX-License-Identifier: GPL-2.0-only
-- Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

local look = require("./look")
local actions = require("./actions")
local weekView = {}
local LABEL = 41
local HOUR = 36
local HOURS = 9
local STEP = 15
local DEFAULT_HOUR = 9
local TIMELINE = HOURS * HOUR
local DAY_HEIGHT = 24 * HOUR
local HEADER_HEIGHT = 43
local ALL_DAY_HEIGHT = 25
local GRID_HEIGHT = HEADER_HEIGHT + ALL_DAY_HEIGHT + TIMELINE
local DIVIDER = "foreground/0.11"
local POINTER = { axis = "y", source = "pointer", threshold = 4 }
local MOVE = { axis = "free", source = "pointer", threshold = 5 }
local SWIPE = { axis = "x", source = "scroll", threshold = 10, dominance = 1.3, commit = { distance = 56 } }
local CARD_MOTION = { duration = 0.16, curve = "easeOut" }
-- Keep the collapsing card above the grid even at the slowest shell animation speed (0.25×).
local CARD_SETTLE = CARD_MOTION.duration / 0.25
local CARD_FONT = { size = 11, weight = "medium" }
local CARD_TITLE_INSET = 7
local CONTENT_RETRY = 5 * 60
-- Leave room below the shell's per-callback command limit.
local CONTENT_BATCH = 12

local function clock(minute)
    return string.format("%02d:%02d", minute // 60, minute % 60)
end

local function displayClock(minute)
    local hour = minute // 60
    return string.format("%d:%02d %s", (hour + 11) % 12 + 1, minute % 60, if hour < 12 then "AM" else "PM")
end

local function displayTime(time)
    local hour, minute = string.match(time, "^(%d%d):(%d%d)$")
    return if hour and minute then displayClock(tonumber(hour) * 60 + tonumber(minute)) else time
end

local function editTime(time)
    local hourText, minuteText, period = string.match(string.upper(time), "^(%d%d?):(%d%d)%s*([AP]M)$")
    local hour, minute = tonumber(hourText), tonumber(minuteText)
    if not hour or not minute or hour < 1 or hour > 12 or minute > 59 then return nil end
    return clock((hour % 12) * 60 + minute + (if period == "PM" then 720 else 0))
end

local function dateTime(day, minute)
    if minute < 1440 then return day.date, displayClock(minute) end
    -- Use the next local day, including on a daylight saving transition.
    return os.date("%Y-%m-%d", day.start + 28 * 3600), displayClock(0)
end

local function action(text, callback, width, primary, height)
    return ui.stack{ w = width, h = height or 28, radius = look.radius(6), hover = look.hover, onClick = callback,
        fill = if primary then "accent" else "foreground/0.06",
        help = text,
        look.text{ text = text, size = 12, maxWidth = width - 9, weight = "medium",
            color = if primary then "accentForeground" else "foreground" } }
end

local function clearEditor(ctx)
    ctx.state.weekEditor = nil
    ctx.state.weekError = nil
end

local function setEditor(ctx, editor)
    ctx.state.weekEditorRevision = (ctx.state.weekEditorRevision or 0) + 1
    ctx.state.weekEditor = editor
    ctx.state.weekError = nil
end

local function startDraft(ctx, model, day, start, finish, allDay)
    if ctx.state.weekPending or #model.destinations == 0 then return end
    local endDay, endTime = dateTime(day, finish)
    setEditor(ctx, { mode = "edit", title = "", location = "", startDay = day.date,
        endDay = if allDay then day.date else endDay, startTime = displayClock(start), endTime = endTime,
        allDay = allDay, destination = model.defaultDestination or model.destinations[1].id })
end

local function showEvent(ctx, entry)
    if not ctx.state.weekPending then setEditor(ctx, { mode = "detail", entry = entry }) end
end

local function editEvent(ctx, entry)
    setEditor(ctx, { mode = "edit", event = entry.event.id, entry = entry,
        title = entry.event.title, location = entry.event.location or "", destination = entry.event.calendarID,
        allDay = entry.event.allDay, startDay = entry.startDay, endDay = entry.endDay,
        startTime = displayTime(entry.startTime), endTime = displayTime(entry.endTime) })
end

local function send(ctx, payload)
    if ctx.state.weekPending then return end
    local request = string.format("%s:%s:%s", tostring(os.time()), tostring(os.clock()),
        tostring(ctx.state.weekEditorRevision or 0))
    payload.request = request
    ctx.state.weekPending = request
    ctx.state.weekError = nil
    omniwm.run("calendar edit " .. json.encode(payload))
end

local function commit(ctx)
    local draft = ctx.state.weekEditor
    send(ctx, { kind = "save", event = draft.event, title = draft.title, startDay = draft.startDay, endDay = draft.endDay,
        startTime = editTime(draft.startTime), endTime = editTime(draft.endTime), allDay = draft.allDay,
        destination = draft.destination, location = draft.location })
end

local function refreshResult(ctx, result)
    if not result or result.request ~= ctx.state.weekPending then return end
    ctx.state.weekPending = nil
    if result.error then
        ctx.state.weekError = result.error
        return
    end
    clearEditor(ctx)
    ctx.state.weekUndo = result.undo
end

local function errorLabel(error)
    if error == "invalidTime" then return omniwm.l10n("Enter a valid date and time range.") end
    if error == "missingTitle" then return omniwm.l10n("Enter an event title.") end
    if error == "destination" then return omniwm.l10n("Choose a writable calendar.") end
    if error == "access" then return omniwm.l10n("Allow Calendar Access") end
    if error == "readOnly" then return omniwm.l10n("This event is read-only.") end
    if error == "unavailable" or error == "moved" then return omniwm.l10n("This event changed in Calendar.") end
    return omniwm.l10n("Couldn’t update Calendar.")
end

local function browseWeek(ctx, command)
    if ctx.state.weekPending then return end
    clearEditor(ctx)
    ctx.state.weekDrag = nil
    ctx.state.weekHover = nil
    ctx.state.weekRaised = nil
    omniwm.run(command)
end

local function swipeWeek(ctx, event)
    if event.phase == "ended" and event.precise and event.committed
        and not ctx.state.weekEditor and not ctx.state.weekDrag then
        browseWeek(ctx, if event.dx > 0 then "calendar week next" else "calendar week previous")
    end
end

local function nav(ctx, model, width)
    local function browse(command)
        return function(next) browseWeek(next, command) end
    end
    return ui.row{ w = width, gap = 4,
        look.text{ text = model.title, size = 17, weight = "semibold", grow = 1, maxWidth = width - 188 },
        look.button("chevron.left", browse("calendar week previous"), { help = omniwm.l10n("Previous week") }),
        action(omniwm.l10n("Today"), browse("calendar week today"), 52),
        look.button("chevron.right", browse("calendar week next"), { help = omniwm.l10n("Next week") }),
        look.button(if ctx.state.weekWide then "arrow.down.right.and.arrow.up.left" else "arrow.up.left.and.arrow.down.right",
            function(next) next.state.weekWide = not next.state.weekWide end,
            { help = if ctx.state.weekWide then omniwm.l10n("Compact calendar") else omniwm.l10n("Expand calendar") }),
        look.button("arrow.up.forward.app", "calendar open", { help = omniwm.l10n("Open Calendar") }) }
end

local function spanLabel(event)
    if event.allDay then return omniwm.l10n("All day") end
    return if event.time ~= "" then event.time else event.day
end

local function eventTitle(event)
    return if event.title ~= "" then event.title else omniwm.l10n("Untitled event")
end

local function measureTitle(ctx, fit, title)
    local width = fit.widths[title]
    if not width then
        width = ctx.format.measure(title, CARD_FONT)
        fit.widths[title] = width
    end
    return width
end

local function titleLines(ctx, fit, title, width, height)
    if measureTitle(ctx, fit, title) <= width then return 1 end
    if height < fit.twoLineHeight then return nil end

    local byWidth = fit.wrapped[width]
    if not byWidth then
        byWidth = {}
        fit.wrapped[width] = byWidth
    end
    if byWidth[title] == nil then
        -- Measure a third line so a title that would be truncated after two never qualifies.
        local measuredWidth, wrapped = ctx.format.measure(title, { size = CARD_FONT.size, weight = CARD_FONT.weight,
            maxWidth = width, lines = 3 })
        byWidth[title] = if measuredWidth <= width then wrapped else 0
    end
    local wrapped = byWidth[title]
    if wrapped > 0 and wrapped <= fit.twoLineHeight then return 2 end
    return nil
end

local function fallbackTitle(ctx, fit, title, width, height)
    local prefix, lines = "", 1
    local firstWord
    for word in string.gmatch(title, "%S+") do
        firstWord = firstWord or word
        local nextWord = if prefix == "" then word else prefix .. " " .. word
        local nextLines = titleLines(ctx, fit, nextWord, width, height)
        if not nextLines then break end
        prefix, lines = nextWord, nextLines
    end
    if prefix ~= "" then return prefix, lines end

    local initials = ""
    for word in string.gmatch(title, "%S+") do
        local nextInitial = initials .. string.sub(word, 1, (utf8.offset(word, 2) or (#word + 1)) - 1)
        if measureTitle(ctx, fit, nextInitial) > width then break end
        initials = nextInitial
    end
    if not firstWord or initials ~= "" and firstWord ~= title then return initials, 1 end

    -- A single long word can still leave a useful prefix in a narrow column.
    for index in utf8.codes(firstWord) do
        local nextByte = utf8.offset(firstWord, 2, index) or (#firstWord + 1)
        local part = string.sub(firstWord, 1, nextByte - 1)
        if measureTitle(ctx, fit, part) > width then break end
        prefix = part
    end
    return prefix, 1
end

local function queueCardContent(fit, event, width)
    if event.title == "" then return end
    local key = (if width then "title:" else "symbol:") .. event.id
    local budget = width or 0
    local previous = fit.attempts[key]
    local recent = previous and previous.title == event.title and previous.width <= budget
        and math.abs(fit.now - previous.requested) < CONTENT_RETRY
    local queued = fit.requests[key]
    if queued then
        queued.width = math.min(queued.width, budget)
    elseif not recent and fit.count < CONTENT_BATCH then
        fit.requests[key] = { id = event.id, title = event.title, width = budget, requested = fit.now }
        fit.count += 1
    end
end

local function compactTitle(ctx, fit, event, title, width, height)
    local lines = titleLines(ctx, fit, title, width, height)
    if lines then return title, lines end
    local subject, number = string.match(title, "^[^%w]*([A-Z][A-Z ]-)%s+(%d%d%d[A-Z]?)%f[%W]")
    local code = subject and ((if subject == "PHYSICS" then "PHYS" else subject) .. " " .. number)
    local officeStart, officeEnd = string.find(string.lower(title), "%f[%w]office%s+hours%f[%W]")
    if officeStart then
        local shortened = string.sub(title, 1, officeStart - 1) .. "OH" .. string.sub(title, officeEnd + 1)
        local candidates = if code then { shortened, code .. " OH", number .. " OH", "OH" }
            else { shortened, "OH" }
        for _, candidate in candidates do
            local candidateLines = titleLines(ctx, fit, candidate, width, height)
            if candidateLines then return candidate, candidateLines end
        end
    end
    if code then
        local codeLines = titleLines(ctx, fit, code, width, height)
        if codeLines then return code, codeLines end
        if measureTitle(ctx, fit, number) <= width then return number, 1 end
    end
    if event.compactTitle then
        local summaryLines = titleLines(ctx, fit, event.compactTitle, width, height)
        if summaryLines then return event.compactTitle, summaryLines end
    end

    -- The shared model uses 10 pt regular. Leave some room for the card's 11 pt medium text.
    queueCardContent(fit, event, math.max(1, math.floor(width * 0.85)))
    return fallbackTitle(ctx, fit, title, width, height)
end

local function flushCardContent(fit)
    if fit.count == 0 then return end
    local timer = omniwm.after(0.01, function()
        for _, request in fit.requests do
            if request.width == 0 then
                omniwm.run("calendar pick-week-symbol " .. request.id)
            else
                omniwm.run("calendar fit-week-title " .. request.width .. " " .. request.id)
            end
        end
    end)
    if timer then
        for key, request in fit.requests do fit.attempts[key] = request end
    end
end

local function expandedFrame(ctx, title, measured, frame, bounds)
    local width = math.min(math.max(frame.w, math.ceil(measured) + 14), bounds.w - 4)
    local _, textHeight = ctx.format.measure(title, { size = 11, weight = "medium",
        maxWidth = width - CARD_TITLE_INSET, lines = 255 })
    local height = math.max(frame.h, math.ceil(textHeight) + 6)
    return {
        w = width, h = height,
        x = math.clamp(frame.x + (frame.w - width) / 2, 2, bounds.w - width - 2),
        y = math.clamp(frame.y + (frame.h - height) / 2, 0, math.max(0, bounds.h - height)),
    }
end

local function hoverCard(ctx, phase, key, overflows)
    local state = ctx.state
    if phase == "began" then
        state.weekHover = key
        if overflows then
            local raised = state.weekRaised or {}
            local previous = raised[key]
            if previous and previous.timer then previous.timer:cancel() end
            state.weekRaiseOrder = (state.weekRaiseOrder or 0) + 1
            raised[key] = { order = state.weekRaiseOrder }
            state.weekRaised = raised
        end
    elseif state.weekHover == key then
        state.weekHover = nil
        local raised = state.weekRaised
        local layer = raised and raised[key]
        if layer then
            layer.timer = omniwm.after(CARD_SETTLE, function()
                if raised[key] == layer then raised[key] = nil end
            end)
            if not layer.timer then raised[key] = nil end
        end
    end
end

local function addCard(ctx, cards, entry, day, frame, bounds, gesture)
    local event = entry.event
    local title = eventTitle(event)
    local key = event.id .. "@" .. day
    local hovered = ctx.state.weekHover == key and not ctx.state.weekEditor and not ctx.state.weekDrag
    local usesIcon = frame.w < 26 or frame.h < 15
    local measured = measureTitle(ctx, cards.fit, title)
    local overflows = usesIcon or measured > frame.w - CARD_TITLE_INSET
    local expanded = if hovered and overflows then expandedFrame(ctx, title, measured, frame, bounds) else nil
    local body = expanded or frame
    local titleWidth = math.max(1, body.w - CARD_TITLE_INSET)
    local label, lines = title, 255
    if not expanded then
        if usesIcon then
            if not event.compactSymbol then queueCardContent(cards.fit, event, nil) end
        else
            label, lines = compactTitle(ctx, cards.fit, event, title, titleWidth, body.h - 2)
        end
    end
    local caption = if usesIcon and not expanded then look.glyph{
        name = event.compactSymbol or "calendar", size = math.min(11, frame.w - 5, frame.h - 3),
        weight = "medium", dx = 1, animate = CARD_MOTION, decorative = true,
    } else look.text{
        text = label, size = CARD_FONT.size, weight = CARD_FONT.weight, maxWidth = titleWidth,
        lines = lines, align = "leading", dx = 4, animate = CARD_MOTION, decorative = true,
    }
    local raised = ctx.state.weekRaised
    local layer = raised and raised[key]
    -- The painted card can grow across columns while its hover and drag target stays on the event's slot.
    local card = ui.stack{ key = key, w = frame.w, h = frame.h, align = "topLeading", dx = frame.x, dy = frame.y,
        hoverDelay = if raised and raised[ctx.state.weekHover] then 0 else 0.12,
        onHover = function(ctx, event)
            hoverCard(ctx, event.phase, key, overflows)
        end,
        onClick = function(ctx) showEvent(ctx, entry) end,
        gesture = if gesture then MOVE else nil, onGesture = gesture,
        gestureEvents = if gesture then "all" else nil, cursor = if gesture then "grab" else "pointer",
        ui.stack{ key = "body-" .. key, w = body.w, h = body.h, align = "topLeading",
            dx = body.x - frame.x, dy = body.y - frame.y, animate = CARD_MOTION,
            fill = "surface", border = DIVIDER, borderWidth = 1, radius = look.radius(4), decorative = true,
            shadow = if expanded then "#00000045" else nil, shadowRadius = 7,
            ui.box{ w = body.w - 2, h = body.h - 2, radius = look.radius(3), fill = event.color,
                opacity = if hovered then 0.25 else 0.18, animate = CARD_MOTION, decorative = true },
            ui.box{ w = 2, h = body.h - 4, radius = 1, fill = event.color, align = "leading", dx = 1,
                animate = CARD_MOTION, decorative = true },
            caption } }
    if layer then
        cards.raised[#cards.raised + 1] = { card = card, order = layer.order }
    else
        cards[#cards + 1] = card
    end
end

local function overlayCards(props, cards, foreground)
    for _, card in ipairs(cards) do props[#props + 1] = card end
    table.sort(cards.raised, function(a, b) return a.order < b.order end)
    for _, layer in cards.raised do props[#props + 1] = layer.card end
    props[#props + 1] = foreground
    return ui.stack(props)
end

local function preview(drag, metrics)
    local start = math.max(metrics.start, drag.start)
    local finish = math.min(metrics.finish, drag.finish)
    if finish <= start then return nil end
    local height = (finish - start) * HOUR / 60
    return ui.stack{ key = "draft-preview", align = "topLeading", dy = (start - metrics.start) * HOUR / 60,
        dx = 1, h = height, w = metrics.cell - 2, decorative = true, radius = look.radius(4),
        fill = "accent/0.30", border = "accent", borderWidth = 1,
        if height >= 20 then look.text{ text = displayClock(drag.start), size = 11, weight = "semibold",
            maxWidth = metrics.cell - 7, decorative = true } else nil }
end

local function createGesture(model, day, minute, metrics)
    return function(ctx, event)
        if event.phase == "cancelled" or ctx.state.weekPending then
            ctx.state.weekDrag = nil
            return
        end
        local steps = math.round(event.dy / (STEP * HOUR / 60))
        local edge = math.clamp(minute + steps * STEP, metrics.start, metrics.finish)
        local start = math.min(minute, edge)
        local finish = if edge < minute then minute else math.max(minute + STEP, edge)
        if event.phase == "ended" then
            ctx.state.weekDrag = nil
            startDraft(ctx, model, day, start, finish, false)
        else
            ctx.state.weekDrag = { day = day.date, start = start, finish = finish }
        end
    end
end

local function moveGesture(model, dayIndex, entry, metrics)
    return function(ctx, event)
        if event.phase == "cancelled" or ctx.state.weekPending then
            ctx.state.weekDrag = nil
            return
        end
        local index = math.clamp(dayIndex + math.round(event.dx / metrics.cell), 1, #model.days)
        local day = model.days[index]
        local steps = math.round(event.dy / (STEP * HOUR / 60))
        local start = math.clamp(entry.startMinute + steps * STEP, metrics.start, metrics.finish - STEP)
        if event.phase == "ended" then
            ctx.state.weekDrag = nil
            if day.date ~= entry.startDay or start ~= entry.startMinute then
                send(ctx, { kind = "move", event = entry.event.id, startDay = day.date, startTime = clock(start) })
            end
        else
            ctx.state.weekDrag = { day = day.date, start = start, finish = start + entry.endMinute - entry.startMinute }
        end
    end
end

local function lane(ctx, model, day, index, metrics, cards, bounds)
    local writable = #model.destinations > 0
    local cell = metrics.cell
    local layers = { key = "timeline-" .. day.date, w = cell, h = DAY_HEIGHT }
    local slots = { w = cell, h = DAY_HEIGHT, gap = 0, align = "topLeading" }
    for minute = metrics.start, metrics.finish - STEP, STEP do
        slots[#slots + 1] = ui.stack{ key = "slot-" .. minute, w = cell, h = HOUR * STEP / 60,
            hover = if writable then "accent/0.12" else nil, cursor = if writable then "pointer" else nil,
            help = if writable then day.label .. " · " .. displayClock(minute) else nil,
            onClick = if writable then function(next)
                startDraft(next, model, day, minute, math.min(metrics.finish, minute + 30), false)
            end else nil,
            gesture = if writable then POINTER else nil,
            onGesture = if writable then createGesture(model, day, minute, metrics) else nil,
            gestureEvents = if writable then "all" else nil,
            if minute % 60 == 0 then ui.box{ w = cell, h = 1, align = "top", fill = DIVIDER, decorative = true } else nil }
    end
    layers[#layers + 1] = ui.column(slots)
    layers[#layers + 1] = ui.box{ w = 1, h = DAY_HEIGHT, align = "leading", fill = DIVIDER, decorative = true }
    local group, columns, groupEnd = {}, {}, 0
    local x = LABEL + (index - 1) * cell
    local function appendGroup()
        local width = cell / #columns
        for _, member in group do
            local entry, column = member.entry, member.column
            local top = math.max(metrics.start, entry.startMinute)
            local bottom = math.min(metrics.finish, entry.endMinute)
            local y = (top - metrics.start) * HOUR / 60
            local height = math.min(DAY_HEIGHT - y, math.max(12, (bottom - top) * HOUR / 60 - 1))
            local gesture = if entry.event.canEdit and entry.startDay == day.date and entry.endDay == day.date
                    and entry.startMinute >= metrics.start
                then moveGesture(model, index, entry, metrics) else nil
            if width >= 13 and height >= 6 then
                addCard(ctx, cards, entry, day.date,
                    { x = x + (column - 1) * width + 1, y = y, w = width - 2, h = height }, bounds, gesture)
            end
        end
        table.clear(group)
        table.clear(columns)
    end
    for _, entry in day.events do
        if entry.event.allDay or entry.endMinute <= metrics.start or entry.startMinute >= metrics.finish then continue end
        if #group > 0 and entry.startMinute >= groupEnd then appendGroup() end
        groupEnd = math.max(if #group > 0 then groupEnd else 0, entry.endMinute)
        local column = 1
        while columns[column] and columns[column] > entry.startMinute do column += 1 end
        columns[column] = entry.endMinute
        group[#group + 1] = { entry = entry, column = column }
    end
    if #group > 0 then appendGroup() end
    local drag = ctx.state.weekDrag
    if drag and drag.day == day.date then
        layers[#layers + 1] = preview(drag, metrics)
    end
    return ui.stack(layers)
end

local function showDay(ctx, day)
    setEditor(ctx, { mode = "day", day = day })
end

local function grid(ctx, model, width)
    local metrics = { start = 0, finish = 1440, cell = (width - LABEL) / 7 }
    local first = model.days[1] and model.days[1].date
    local cache = ctx.state.weekTitleCache
    if not cache or cache.first ~= first then
        local _, twoLineHeight = ctx.format.measure("Ag\nAg", { size = CARD_FONT.size, weight = CARD_FONT.weight,
            maxWidth = 100, lines = 2 })
        cache = { first = first, attempts = {}, widths = {}, wrapped = {}, twoLineHeight = twoLineHeight }
        ctx.state.weekTitleCache = cache
    end
    local fit = { attempts = cache.attempts, widths = cache.widths, wrapped = cache.wrapped,
        twoLineHeight = cache.twoLineHeight, now = ctx.data.seconds, requests = {}, count = 0 }
    local allDayCards, timedCards = { raised = {}, fit = fit }, { raised = {}, fit = fit }
    local gridBounds, timelineBounds = { w = width, h = GRID_HEIGHT }, { w = width, h = DAY_HEIGHT }
    local headers = { w = width, gap = 0, ui.stack{ w = LABEL, h = HEADER_HEIGHT,
        look.text{ text = model.zone, size = 10, color = "secondaryForeground", maxWidth = LABEL - 4 } } }
    local allDays = { w = width, gap = 0, ui.stack{ w = LABEL, h = ALL_DAY_HEIGHT,
        look.text{ text = omniwm.l10n("All day"), size = 10, color = "secondaryForeground", maxWidth = LABEL - 3 } } }
    local marks = { w = LABEL, gap = 0 }
    for index = 1, 24 do
        marks[#marks + 1] = ui.stack{ w = LABEL, h = HOUR,
            look.text{ text = model.hours[index] or "", size = 10, color = "secondaryForeground", maxWidth = LABEL - 4,
                align = "topTrailing", dy = 3, dx = -4 } }
    end
    local rows = { w = width, gap = 0, ui.column(marks) }
    local nowLine
    for index, day in model.days do
        headers[#headers + 1] = ui.column{ key = day.date, w = metrics.cell, h = HEADER_HEIGHT, gap = 0, center = true,
            fill = if day.today then "accent/0.21" else "foreground/0.04",
            hover = look.hover, onClick = function(next) showDay(next, day) end, help = day.label,
            look.text{ text = day.weekday, size = 10, color = "secondaryForeground", maxWidth = metrics.cell - 4 },
            look.text{ text = tostring(day.number), size = 15, weight = "semibold",
                color = if day.today then "accent" else "foreground" } }
        local allDay = { key = day.date, w = metrics.cell, h = ALL_DAY_HEIGHT }
        local entries = {}
        for _, entry in day.events do if entry.event.allDay then entries[#entries + 1] = entry end end
        if #entries > 1 then
            allDay[#allDay + 1] = action(omniwm.l10n("%lld all-day events", #entries),
                function(next) showDay(next, day) end, metrics.cell - 4, false, 21)
        elseif entries[1] then
            addCard(ctx, allDayCards, entries[1], day.date,
                { x = LABEL + (index - 1) * metrics.cell + 2, y = HEADER_HEIGHT + 3, w = metrics.cell - 4, h = 19 },
                gridBounds)
        elseif #model.destinations > 0 then
            allDay.onClick = function(next) startDraft(next, model, day, 0, 0, true) end
            allDay.hover = look.hover
            allDay.help = omniwm.l10n("Create all-day event")
        end
        allDays[#allDays + 1] = ui.stack(allDay)
        rows[#rows + 1] = lane(ctx, model, day, index, metrics, timedCards, timelineBounds)
        if day.today then
            local localTime = os.date("*t", ctx.data.seconds)
            local minute = localTime.hour * 60 + localTime.min
            if minute >= metrics.start and minute < metrics.finish then
                nowLine = ui.box{ key = "week-now-line", w = metrics.cell, h = 1, fill = "accent",
                    align = "topLeading", decorative = true, dx = LABEL + (index - 1) * metrics.cell,
                    dy = (minute - metrics.start) * HOUR / 60 }
            end
        end
    end
    flushCardContent(fit)
    local body = ui.column{ w = width, gap = 0, center = false, ui.row(headers), ui.row(allDays),
        ui.column{ key = "week-scroll", w = width, h = TIMELINE, scroll = DEFAULT_HOUR * HOUR,
            onScroll = if ctx.state.weekDrag or ctx.state.weekEditor then function() end else nil,
            overlayCards({ w = width, h = DAY_HEIGHT, ui.row(rows) }, timedCards, nowLine) } }
    local swipeEnabled = not ctx.state.weekDrag and not ctx.state.weekEditor and not ctx.state.weekPending
    return overlayCards({ key = "week-grid", w = width, h = GRID_HEIGHT, radius = look.radius(8),
        gesture = if swipeEnabled then SWIPE else nil, onGesture = if swipeEnabled then swipeWeek else nil,
        fill = "foreground/0.035", border = DIVIDER, borderWidth = 1, body }, allDayCards)
end

local function field(ctx, draft, key, label, width, limit)
    return ui.column{ w = width, gap = 2, center = false,
        look.text{ text = label, size = 11, color = "secondaryForeground", maxWidth = width },
        ui.input{ key = key .. "-" .. tostring(ctx.state.weekEditorRevision), w = width, h = 26, radius = look.radius(5),
            fill = "foreground/0.07", size = 12, text = draft[key], maxLength = limit, help = label,
            focus = key == "title", onChange = function(next, event)
                if next.state.weekEditor ~= draft then return end
                draft[key] = event.text
                next.state.weekError = nil
            end, onCancel = function(next) if not next.state.weekPending then clearEditor(next) end end } }
end

local function editor(ctx, model, width)
    local draft = ctx.state.weekEditor
    local pending = ctx.state.weekPending
    local w = math.min(330, width - 16)
    local inner = w - 20
    local half = (inner - 6) / 2
    local title = if draft.mode == "edit" then
            (if draft.event then omniwm.l10n("Edit Event") else omniwm.l10n("New Event"))
        elseif draft.mode == "day" then draft.day.label
        elseif draft.mode == "remove" then omniwm.l10n("Delete Event?")
        else if draft.entry.event.title == "" then omniwm.l10n("Untitled event") else draft.entry.event.title
    local rows = { key = "week-inspector", w = w, align = "topTrailing", dx = -7, dy = 7, pad = 10, gap = 6,
        center = false, fill = "surface", radius = look.radius(10), border = "border", borderWidth = 1,
        shadow = "#00000055", shadowRadius = 12, onClick = function() end,
        ui.row{ w = inner, gap = 4, look.text{ text = title, size = 14, weight = "semibold", maxWidth = inner - 30, grow = 1 },
            look.button("xmark", function(next) if not next.state.weekPending then clearEditor(next) end end,
                { help = omniwm.l10n("Close") }) } }
    if draft.mode == "day" then
        local events = { w = inner, gap = 2, center = false, scroll = true,
            h = math.min(250, math.max(28, #draft.day.events * 31)) }
        for _, entry in draft.day.events do
            local title = entry.event.title .. " · " .. spanLabel(entry.event)
            events[#events + 1] = actions.row("calendar", title, function(next) showEvent(next, entry) end, inner, true)
        end
        if #events == 0 then events[1] = look.text{ text = omniwm.l10n("No events"), size = 12 } end
        rows[#rows + 1] = ui.column(events)
    elseif draft.mode == "detail" then
        local entry = draft.entry
        local event = entry.event
        rows[#rows + 1] = look.text{ text = entry.startDay .. (if event.allDay then " · " .. omniwm.l10n("All day")
            else " · " .. displayTime(entry.startTime) .. " – " .. (if entry.endDay ~= entry.startDay then entry.endDay .. " " else "")
                .. displayTime(entry.endTime)), size = 12, maxWidth = inner }
        rows[#rows + 1] = look.text{ text = event.calendar, size = 12, maxWidth = inner, color = "secondaryForeground" }
        if event.location then rows[#rows + 1] = look.text{ text = event.location, size = 12, maxWidth = inner, lines = 2 } end
        rows[#rows + 1] = ui.row{ w = inner, gap = 6,
            action(omniwm.l10n("Open Calendar"), "calendar open " .. event.id, 110),
            ui.box{ grow = 1, h = 1 },
            if event.canEdit then action(omniwm.l10n("Edit"), function(next) editEvent(next, entry) end, 60, true) else nil }
    elseif draft.mode == "remove" then
        rows[#rows + 1] = look.text{ text = if draft.entry.event.recurring then
            omniwm.l10n("Delete this occurrence?") else draft.title, size = 12, lines = 2, maxWidth = inner }
        rows[#rows + 1] = ui.row{ w = inner, gap = 6, ui.box{ grow = 1, h = 1 },
            action(omniwm.l10n("Cancel"), function(next) if not pending then draft.mode = "edit" end end, 72),
            action(omniwm.l10n("Delete"), function(next) send(next, { kind = "remove", event = draft.event }) end, 72, true) }
    else
        local destinations = model.destinations
        local index = 0
        for i, destination in destinations do if draft.destination == destination.id then index = i break end end
        local destination = destinations[index]
        rows[#rows + 1] = field(ctx, draft, "title", omniwm.l10n("Title"), inner, 160)
        rows[#rows + 1] = ui.row{ w = inner, gap = 6,
            field(ctx, draft, "startDay", omniwm.l10n("Start date"), half, 10),
            field(ctx, draft, "endDay", omniwm.l10n("End date"), half, 10) }
        if not draft.allDay then
            rows[#rows + 1] = ui.row{ w = inner, gap = 6,
                field(ctx, draft, "startTime", omniwm.l10n("Start time (AM/PM)"), half, 8),
                field(ctx, draft, "endTime", omniwm.l10n("End time (AM/PM)"), half, 8) }
        end
        rows[#rows + 1] = ui.row{ w = inner, gap = 6,
            action((if draft.allDay then "✓ " else "○ ") .. omniwm.l10n("All day"),
                function() if not pending then draft.allDay = not draft.allDay end end, half),
            action((destination and destination.title or omniwm.l10n("Calendar")) .. " ↻", function()
                if not pending and #destinations > 0 then draft.destination = destinations[index % #destinations + 1].id end
            end, half) }
        rows[#rows + 1] = field(ctx, draft, "location", omniwm.l10n("Location"), inner, 256)
        rows[#rows + 1] = ui.row{ w = inner, gap = 5,
            if draft.event then action(omniwm.l10n("Delete"), function() if not pending then draft.mode = "remove" end end, 70) else nil,
            ui.box{ grow = 1, h = 1 },
            action(omniwm.l10n("Cancel"), function(next) if not pending then clearEditor(next) end end, 70),
            action(if pending then omniwm.l10n("Saving…") else omniwm.l10n("Save"), commit, 75, true) }
    end
    if ctx.state.weekError then
        rows[#rows + 1] = look.text{ text = errorLabel(ctx.state.weekError), size = 11, color = "error", maxWidth = inner, lines = 2 }
    end
    return ui.column(rows)
end

function weekView.width(ctx)
    return if ctx.state.weekWide then 720 else 518
end

function weekView.content(ctx, data, width)
    refreshResult(ctx, data.editResult)
    local model = data.week
    local rows = { w = width, gap = 7, center = false, nav(ctx, model, width) }
    rows[#rows + 1] = ui.stack{ key = "week-timeline", w = width, h = GRID_HEIGHT,
        grid(ctx, model, width), if ctx.state.weekEditor then editor(ctx, model, width) else nil }
    local error = ctx.state.weekError
    if not ctx.state.weekEditor and (error or ctx.state.weekUndo) then
        rows[#rows + 1] = ui.row{ w = width, gap = 6,
            look.text{ text = if error then errorLabel(error) else omniwm.l10n("Event moved"),
                size = 11, color = if error then "error" else "secondaryForeground", grow = 1, maxWidth = width - 74 },
            if ctx.state.weekUndo then action(omniwm.l10n("Undo"),
                function(next) send(next, { kind = "undo", event = next.state.weekUndo }) end, 63) else nil }
    end
    return ui.column(rows)
end

return table.freeze(weekView)
