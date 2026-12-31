-- With the pill set to open by keyboard only, it is steered with its key held (Settings > Pill > Key to hold): Left and
-- Right choose an icon, Enter opens it. With Super or another modifier as that key, those may have shortcuts of their
-- own, so this keeps track of them as they are made (it has to load before the binds) and sets them aside for as long as
-- the pill is open. Everything else works on meanwhile.

local ours = {
    LEFT   = "quickshell:pillLeft",
    RIGHT  = "quickshell:pillRight",
    RETURN = "quickshell:pillEnter",
}

local theirs, aside, lent = {}, {}, {}
local real_bind = hl.bind

-- "ctrl+super" and "SUPER + CTRL" are the same to a shortcut
local function sorted(mods)
    local list = {}
    for mod in tostring(mods):upper():gmatch("[^%s+]+") do
        list[#list + 1] = mod
    end
    table.sort(list)
    return table.concat(list, "+")
end

hl.bind = function(keys, ...)
    local bind = real_bind(keys, ...)
    local mods, key = tostring(keys):upper():gsub("%s", ""):match("^(.-)%+?([^+]+)$")
    if bind and key and ours[key] then
        theirs[#theirs + 1] = { mods = sorted(mods), bind = bind }
    end
    return bind
end

local turn = 0

-- Called by the pill: true as it opens under its key, false as it closes. `mods` are the modifiers down meanwhile, as in
-- "CTRL"; empty when the key isn't one.
function pill_keys(on, mods)
    turn = turn + 1
    for _, bind in ipairs(lent) do
        pcall(function() bind:remove() end)
    end
    for _, bind in ipairs(aside) do
        pcall(function() bind:set_enabled(true) end)
    end
    lent, aside = {}, {}
    if not on then
        return
    end
    mods = mods or "SUPER"
    for _, t in ipairs(theirs) do
        if t.mods == sorted(mods) then
            aside[#aside + 1] = t.bind
            pcall(function() t.bind:set_enabled(false) end)
        end
    end
    for key, name in pairs(ours) do
        lent[#lent + 1] = real_bind(mods == "" and key or mods .. " + " .. key, hl.dsp.global(name))
    end
    -- the pill lets go after 15 s at the latest, unless it crashed
    local mine = turn
    hl.timer(function()
        if turn == mine then
            pill_keys(false)
        end
    end, { timeout = 17000, type = "oneshot" })
end
