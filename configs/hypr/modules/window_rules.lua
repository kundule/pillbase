hl.window_rule({
    name           = "suppress-maximize",
    match          = { class = ".*" },
    suppress_event = "maximize",
})

hl.window_rule({
    name  = "fix-xwayland-drags",
    match = {
        class      = "^$",
        title      = "^$",
        xwayland   = true,
        float      = true,
        fullscreen = false,
        pin        = false,
    },
    no_focus = true,
})

hl.window_rule({
    name  = "float-system-dialogs",
    match = { class = "(pavucontrol|nm-connection-editor|blueman-manager|org.kde.polkit-kde-authentication-agent-1|xdg-desktop-portal-gtk)" },
    float = true,
})

hl.window_rule({
    name  = "float-file-pickers",
    match = { title = "(Open File|Save File|Save As|Choose Files|Open Folder)" },
    float = true,
})

hl.window_rule({
    name  = "float-ghosttype",
    match = { class = "Ghosttype-app" },
    float = true,
})

hl.window_rule({
    name  = "float-spotify",
    match = { class = "[Ss]potify" },
    float = true,
})

hl.window_rule({
    name  = "float-qalculate",
    match = { class = "io.github.Qalculate.qalculate-qt" },
    float = true,
})

hl.window_rule({
    name   = "float-dolphin",
    match  = { class = "org.kde.dolphin" },
    float  = true,
    size   = { 1500, 850 },
    center = true,
})

hl.window_rule({
    name   = "float-vibelark",
    match  = { class = "App", title = "VibeLark" },
    float  = true,
    size   = { 1480, 960 },
    center = true,
})

hl.window_rule({
    name   = "float-pillbase-settings",
    match  = { class = "org.quickshell", title = "Pillbase Settings" },
    float  = true,
    center = true,
})

hl.window_rule({
    name         = "idle-inhibit-fullscreen",
    match        = { class = ".*" },
    idle_inhibit = "fullscreen",
})

-- Keep the pill from fading when the session lock hides and restores its layer,
-- so it never pops back in out of sync with the shot the lock morph collapses onto.
hl.layer_rule({
    name    = "pill-no-fade",
    match   = { namespace = "pill" },
    no_anim = true,
})

local ok, stashApps = pcall(require, "modules.stash-apps")
if ok and type(stashApps) == "table" then
    for _, cls in ipairs(stashApps) do
        hl.window_rule({
            name      = "stash-" .. cls,
            match     = { class = cls },
            workspace = "special:stash",
        })
    end
end

-- Spotify maps its window before setting a class, so the class rule above misses
-- it on launch. Its first title is already "Spotify" (or "Spotify Free"), which is
-- how Caelestia routes it into its music special too.
hl.window_rule({
    name      = "stash-spotify-title",
    match     = { initial_title = "^Spotify( Free| Premium)?$" },
    workspace = "special:stash",
})

-- Steam games get their own workspace (10, SUPER+0) and open fullscreen. To keep it on one
-- monitor, put hl.workspace_rule({ workspace = "10", monitor = "DP-1" }) in ~/.config/hypr/local.lua.
-- Proton/Wine games carry class steam_app_<id>; native games and
-- gamescope are caught by the "game" content type or the gamescope class.
-- Steam's own client windows (class "steam") are left alone.
for _, m in ipairs({
    { key = "proton",    match = { class = "^steam_app_\\d+$" } },
    { key = "gamescope", match = { class = "^gamescope$" } },
    { key = "content",   match = { content = "game" } },
}) do
    hl.window_rule({
        name       = "steam-game-" .. m.key,
        match      = m.match,
        workspace  = "10",
        fullscreen = true,
    })
end
