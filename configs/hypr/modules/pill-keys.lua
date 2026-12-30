-- With the pill set to open by keyboard only, it is steered with Super held: Left and Right choose an icon, Enter opens it.
-- Those keys have their own Super shortcuts, so this keeps track of them as they are made (it has to load before the
-- binds) and sets them aside for as long as the pill is open. Everything else on Super works on meanwhile.

local ours = {
    LEFT   = "quickshell:pillLeft",
    RIGHT  = "quickshell:pillRight",
    RETURN = "quickshell:pillEnter",
}

local theirs, lent = {}, {}
local real_bind = hl.bind

hl.bind = function(keys, ...)
    local bind = real_bind(keys, ...)
    local mod, key = tostring(keys):upper():gsub("%s", ""):match("^([^+]+)%+([^+]+)$")
    if bind and mod == "SUPER" and ours[key] then
        theirs[#theirs + 1] = bind
    end
    return bind
end

local turn = 0

-- Called by the pill: true as it opens under Super, false as it closes.
function pill_keys(on)
    turn = turn + 1
    for _, bind in ipairs(lent) do
        pcall(function() bind:remove() end)
    end
    lent = {}
    for _, bind in ipairs(theirs) do
        pcall(function() bind:set_enabled(not on) end)
    end
    if not on then
        return
    end
    for key, name in pairs(ours) do
        lent[#lent + 1] = real_bind("SUPER + " .. key, hl.dsp.global(name))
    end
    -- the pill lets go after 15 s at the latest, unless it crashed
    local mine = turn
    hl.timer(function()
        if turn == mine then
            pill_keys(false)
        end
    end, { timeout = 17000, type = "oneshot" })
end
