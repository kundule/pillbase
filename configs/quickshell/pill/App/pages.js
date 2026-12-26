.pragma library

var sections = [
    { title: "Pill", pages: ["pill", "appearance", "clock", "notifications", "presets"] },
    { title: "Desktop", pages: ["windows", "workspaces", "animation", "wallpaper"] },
    { title: "Devices", pages: ["connections", "display", "input"] },
    { title: "AI", pages: ["ai", "dictation"] },
    { title: "System", pages: ["users", "keybinds", "idlelock", "recorder", "weather", "updates"] }
];

var pages = {
    pill:       { name: "Pill",         kanji: "丸", icon: "minimize",   file: "PagePill.qml",       preview: true,  desc: "The bar on top of every screen" },
    appearance: { name: "Appearance",   kanji: "相", icon: "sparkles",   file: "PageAppearance.qml", preview: true,  desc: "Palette, glyphs, font, icons and motion" },
    clock:      { name: "Clock & date", kanji: "暦", icon: "clock",      file: "PageClock.qml",      preview: true,  desc: "How time and date read in the pill" },
    notifications: { name: "Notifications", kanji: "知", icon: "inbox", file: "PageNotifications.qml", preview: false, desc: "Pill flashes, media and app notifications" },
    presets:    { name: "Presets",      kanji: "型", icon: "palette",    file: "PagePresets.qml",    preview: true,  desc: "Whole pill looks you can switch between" },
    windows:    { name: "Windows",      kanji: "窓", icon: "app-window", file: "PageWindows.qml",    preview: false, desc: "Gaps, corners, blur, shadow and night light" },
    workspaces: { name: "Workspaces",   kanji: "場", icon: "layers",     file: "PageWorkspaces.qml", preview: false, desc: "Special spaces, their keys and apps" },
    animation:  { name: "Animation",    kanji: "動", icon: "waves",      file: "PageAnimation.qml",  preview: false, desc: "Speed and the curve every window moves on" },
    wallpaper:  { name: "Wallpaper",    kanji: "映", icon: "play",       file: "PageWallpaper.qml",  preview: false, desc: "Pick, cycle, and live wallpaper sound and options" },
    connections: { name: "Connections", kanji: "網", icon: "wifi",       file: "PageConnections.qml", preview: false, desc: "Wired, Wi-Fi, Bluetooth and Tailscale" },
    display:    { name: "Display",      kanji: "画", icon: "monitor",    file: "PageDisplay.qml",    preview: false, desc: "Arrange monitors, modes, rotation and HDR" },
    input:      { name: "Input",        kanji: "操", icon: "mouse",      file: "PageInput.qml",      preview: false, desc: "Pointer, keyboard and cursor" },
    users:      { name: "Users",        kanji: "人", icon: "users",      file: "PageUsers.qml",      preview: false, desc: "Your picture, name and password, and other accounts" },
    keybinds:   { name: "Keybinds",     kanji: "鍵", icon: "keyboard",   file: "PageKeybinds.qml",   preview: false, desc: "Every shortcut, searchable and editable" },
    ai:         { name: "AI",           kanji: "文", icon: "sparkles",   file: "PageAi.qml",         preview: false, desc: "Turn the AI features on or off" },
    dictation:  { name: "Dictation",    kanji: "声", icon: "mic",        file: "PageDictation.qml",  preview: false, desc: "Hold a key, talk, and the words land where you type" },
    idlelock:   { name: "Idle & lock",  kanji: "錠", icon: "lock",       file: "PageIdleLock.qml",   preview: false, desc: "When the screen locks, blanks and sleeps" },
    recorder:   { name: "Recorder",     kanji: "録", icon: "video",      file: "PageRecorder.qml",   preview: false, desc: "Frame rate, quality, audio and where clips go" },
    weather:    { name: "Weather",      kanji: "天", icon: "cloud",      file: "PageWeather.qml",    preview: true,  desc: "Town and units" },
    updates:    { name: "Updates",      kanji: "更", icon: "download",   file: "PageUpdates.qml",    preview: false, desc: "Version, changelog and updates" }
};

var home = "pill";

var order = [];
for (var i = 0; i < sections.length; i++)
    order = order.concat(sections[i].pages);
