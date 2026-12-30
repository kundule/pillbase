require("modules.env")
-- A catch-all default ships; this machine's own layout (written by Settings > Display) sits in
-- modules/monitors.lua, untracked, and its rules for named outputs win over the catch-all.
require("modules.monitors-default")
local own = io.open(os.getenv("HOME") .. "/.config/hypr/modules/monitors.lua")
if own then
    own:close()
    require("modules.monitors")
end
require("modules.input")
require("modules.decoration")
require("modules.animations")
require("modules.pill-keys")
require("modules.binds")
require("rishot")
require("modules.window_rules")
require("modules.spaces-apply")
require("modules.stash-lock")
require("modules.autostart")

pcall(require, "modules.private")

-- Personal machine-only hooks (gitignored local.lua: discord, crosshair, ...)
pcall(require, "local")

-- GhostType hotkey (managed by the app)
pcall(require, "ghosttype")
