hl.env("XCURSOR_THEME",   "Bibata-Modern-Ice")
hl.env("XCURSOR_SIZE",    "24")
hl.env("HYPRCURSOR_SIZE", "24")

-- Wayland first, X11 only when an app cannot do Wayland.
hl.env("ELECTRON_OZONE_PLATFORM_HINT", "auto")
hl.env("QT_QPA_PLATFORM", "wayland;xcb")
hl.env("GDK_BACKEND", "wayland,x11,*")
hl.env("MOZ_ENABLE_WAYLAND", "1")
-- SDL is left alone: SDL3 (and sdl2-compat) already pick Wayland, and an old
-- SDL bundled in a game breaks if SDL_VIDEODRIVER names a list it can't parse.
-- Spotify stays on X11: its CEF build has no working Wayland GPU path.

hl.env("QT_QPA_PLATFORMTHEME", "kde")
