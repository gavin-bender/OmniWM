-- SPDX-License-Identifier: GPL-2.0-only
-- Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM
local timer = {}
local record = { mode = "Pomodoro", phase = "Focus", round = 1, completedPomodoros = 0 }
local ringtone = "Radar"
local completion, checkingDeadline, restored
local function save()
    omniwm.store.set("timer", record)
end
local function syncPhone()
    timer.phoneError = nil
    if record.mode == "Pomodoro" and record.ping ~= false and record.deadline then
        local phase = if record.phase == "Focus" then "focus" else "break"
        omniwm.run(string.format("pomodoro-reminder %s %d", phase, record.deadline))
    else
        omniwm.run("pomodoro-reminder cancel")
    end
end
function timer.togglePhone()
    record.ping = record.ping == false
    save()
    syncPhone()
end
local function finish()
    record.deadline, record.remaining = nil, nil
    if record.mode == "Timer" then record.done = true
    elseif record.phase == "Focus" then
        record.completedPomodoros += 1
        record.phase = if record.round == 4 then "Long break" else "Break"
    else record.phase = "Focus"; record.round = record.round % 4 + 1 end
    record.ready = if record.mode == "Pomodoro" then true else nil
    save()
    if record.ready and ringtone ~= "Silent" then omniwm.run("ringtone " .. ringtone) end
end
local function arm(deferFinish)
    if completion then completion:cancel(); completion = nil end
    checkingDeadline = false
    if not record.deadline then return end
    local remaining = record.deadline - os.time()
    if remaining <= 0 and not deferFinish then finish(); return end
    completion = omniwm.after(math.max(0.01, remaining), function()
        completion = nil
        arm()
    end)
    checkingDeadline = deferFinish and completion ~= nil
end
function timer.restore(ctx)
    if restored then return end
    restored = true
    ringtone = ctx.select("settings", "ringtone") or "Radar"
    local saved = omniwm.store.get("timer")
    if type(saved) == "table" and (saved.mode == "Timer" or saved.mode == "Pomodoro")
        and table.find({"Focus", "Break", "Long break"}, saved.phase)
        and type(saved.round) == "number" and saved.round >= 1 and saved.round <= 4
        and (saved.deadline == nil or type(saved.deadline) == "number")
        and (saved.remaining == nil or type(saved.remaining) == "number") then
        record = table.clone(saved)
        local total = saved.completedPomodoros
        record.completedPomodoros = if type(total) == "number" and total >= 0 and total % 1 == 0 then total else 0
        arm()
        if not record.ready then syncPhone() end
    end
end
function timer.read(ctx)
    ringtone = ctx.select("settings", "ringtone") or "Radar"
    local seconds = record.remaining
    if record.deadline then
        seconds = math.max(0, record.deadline - (ctx.data.seconds or os.time()))
        if seconds == 0 and not checkingDeadline and record.deadline <= os.time() then
            -- The wall deadline can pass during sleep while the scheduled delay is still pending.
            -- Finish in a service callback so the alarm can run outside rendering.
            arm(true)
        end
    end
    if not seconds then
        if record.mode == "Timer" then seconds = math.clamp(tonumber(ctx.select("settings", "minutes")) or 10, 1, 180) * 60
        elseif record.phase == "Focus" then seconds = 1500
        elseif record.phase == "Break" then seconds = 300
        else seconds = 900 end
    end
    return record, math.ceil(seconds)
end
function timer.stepRound(step)
    if record.mode ~= "Pomodoro" then return end
    record.round = (record.round - 1 + step) % 4 + 1
    if record.phase ~= "Focus" and not record.deadline and not record.remaining then
        record.phase = if record.round == 4 then "Long break" else "Break"
    end
    save()
end
function timer.mode(mode)
    if mode == record.mode then return end
    if record.deadline and record.deadline <= os.time() then arm() end
    if record.ready then omniwm.run("ringtone stop") end
    record = { mode = mode, phase = "Focus", round = 1, ping = record.ping, completedPomodoros = record.completedPomodoros }
    arm()
    save()
    syncPhone()
end
function timer.toggle(ctx)
    if record.deadline then
        local remaining = record.deadline - os.time()
        if remaining <= 0 then arm(); return end
        record.remaining, record.deadline = remaining, nil
    else
        if record.ready then omniwm.run("ringtone stop"); record.ready = nil end
        local _, duration = timer.read(ctx)
        record.deadline, record.remaining, record.done = os.time() + duration, nil, nil
    end
    arm()
    save()
    syncPhone()
end
function timer.canCancel()
    return record.mode == "Pomodoro" and (record.deadline or record.remaining or record.phase ~= "Focus")
end
function timer.cancel()
    if not timer.canCancel() then return end
    if record.ready then omniwm.run("ringtone stop") end
    if record.phase ~= "Focus" then
        record.phase = "Focus"
        record.round = record.round % 4 + 1
    end
    record.ready = nil
    record.deadline, record.remaining = nil, nil
    arm()
    save()
    syncPhone()
end
function timer.startNext(ctx)
    if record.ready then timer.toggle(ctx) end
end
return timer
