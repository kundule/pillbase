-- Stash lock. special:stash stays on whichever monitor it was opened on, and
-- nothing drags it or the keyboard around:
--   * while the stash is shown, the pointer never moves keyboard focus
--     (follow_mouse 3), so hovering another monitor changes nothing.
--   * clicking a window on another monitor is respected: it gets focus, normal
--     shortcuts work there, and the stash stays put on its own monitor.
--   * while a stash window has focus, a "stash" submap turns off every other
--     shortcut, so Super+Q can only close what is in the stash.
-- Super+S from anywhere hides the stash on its own monitor (it never pulls it
-- across to the focused one). Media, volume, brightness and lock keys still
-- work in the submap (submap_universal in binds.lua).

local HOME  = os.getenv("HOME")
local STASH = "special:stash"

local locked      = false -- stash shown: follow_mouse held at 3
local inSubmap    = false
local savedFollow = nil

local function inStash(w)
    return w ~= nil and w.workspace ~= nil and w.workspace.name == STASH
end

-- The monitor showing the stash, or nil when it is hidden.
local function stashMonitor()
    for _, mo in ipairs(hl.get_monitors()) do
        local s = mo.active_special_workspace
        if s and s.name == STASH then return mo end
    end
    return nil
end

local function focusedMonitor()
    for _, mo in ipairs(hl.get_monitors()) do
        if mo.focused then return mo end
    end
    return nil
end

-- Hide the stash on its own monitor, then hand focus back to the monitor the
-- user was on. Global so it can be run as hyprctl dispatch 'StashRelease()'.
function StashRelease()
    local mo = stashMonitor()
    if not mo then return end
    local back = focusedMonitor()
    -- toggle acts on the focused monitor; make that the stash's own monitor so
    -- the toggle hides it rather than moving it across
    if not mo.focused then hl.dispatch(hl.dsp.focus({ monitor = mo.name })) end
    hl.dispatch(hl.dsp.workspace.toggle_special("stash"))
    if back and back.name ~= mo.name then
        hl.dispatch(hl.dsp.focus({ monitor = back.name }))
    end
end

-- Super+S: hide the stash where it is if it is shown, otherwise open it on the
-- focused monitor.
function StashToggle()
    if stashMonitor() then
        StashRelease()
    else
        hl.dispatch(hl.dsp.workspace.toggle_special("stash"))
    end
end

hl.define_submap("stash", function()
    hl.bind("SUPER + S", function() StashRelease() end)
    hl.bind("SUPER + SHIFT + S", hl.dsp.exec_cmd(HOME .. "/.config/hypr/scripts/special-toggle.sh stash"))
    hl.bind("SUPER + Q",         hl.dsp.window.close())
    hl.bind("SUPER + SHIFT + Q", hl.dsp.window.kill())
    hl.bind("SUPER + F",         hl.dsp.window.fullscreen())
    hl.bind("SUPER + T",         hl.dsp.window.float({ action = "toggle" }))
    hl.bind("SUPER + mouse:272", hl.dsp.window.drag(),   { mouse = true })
    hl.bind("SUPER + mouse:273", hl.dsp.window.resize(), { mouse = true })
end)

local function setSubmap(on)
    if on == inSubmap then return end
    inSubmap = on
    hl.dispatch(hl.dsp.submap(on and "stash" or "reset"))
end

-- Called on every focus or special-workspace change. It never moves focus or
-- the stash; it only follows what the user did.
local function enforce()
    local shown = stashMonitor() ~= nil
    if shown and not locked then
        locked = true
        savedFollow = hl.get_config("input.follow_mouse")
        -- 3: the pointer moves freely but never changes keyboard focus
        hl.config({ input = { follow_mouse = 3 } })
    elseif not shown and locked then
        locked = false
        hl.config({ input = { follow_mouse = savedFollow or 1 } })
    end
    setSubmap(shown and inStash(hl.get_active_window()))
end

hl.on("workspace.special_active", enforce)
hl.on("window.active",            enforce)
hl.on("monitor.focused",          enforce)

-- A config reload rebuilds this module unlocked (and Hyprland drops back to
-- the default submap); pick the state back up if the stash is open right now.
hl.dispatch(hl.dsp.submap("reset"))
enforce()
