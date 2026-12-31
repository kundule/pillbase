pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import "../lib/wallSound.js" as Rules

/**
 * Live wallpaper settings: sound, engine performance switches and each Wallpaper Engine scene's own options.
 * Stored in pillbase/wallpaper-engine.json, which wallpaper.sh reads when it spawns linux-wallpaperengine and mpvpaper;
 * every change is written, then `wallpaper.sh media` respawns only the outputs it touches. Volume and sound on or off
 * respawn nothing that has its sound loaded: wallpaper.sh sets a scene's stream, WallSound a video's mpv.
 * Item keys are the exact paths the wallpaper map holds: a scene's project.json, a video's file.
 */
Singleton {
    id: root

    readonly property string stateDir: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state"))
    readonly property string confPath: stateDir + "/pillbase/wallpaper-engine.json"
    readonly property string mapPath: stateDir + "/pillbase-wallpaper-map"
    readonly property string setScript: Quickshell.env("HOME") + "/.config/hypr/scripts/wallpaper.sh"

    readonly property var defaults: ({
        sound: false,
        volume: 15,
        automute: true,
        soundFrom: "main",
        soundMain: "",
        fps: 30,
        particles: true,
        mouse: true,
        parallax: true,
        pauseCovered: true,
        closeForGames: false
    })

    property var conf: ({})

    readonly property bool sound: val("sound")
    readonly property int volume: val("volume")
    readonly property bool automute: val("automute")
    /** "main": only the main screen's wallpaper is heard (WallSound), "all": every one. */
    readonly property string soundFrom: val("soundFrom")
    /** The chosen main screen, for sound and for the colours, "" for none; WallSound.main is the one that counts. */
    readonly property string soundMain: val("soundMain")
    onSoundMainChanged: colours.restart()

    /** Gives the file time to land. The script does nothing when the colours are from the main screen already. */
    Timer {
        id: colours
        interval: 500
        onTriggered: Quickshell.execDetached(["bash", root.setScript, "palette"])
    }
    readonly property int fps: val("fps")
    readonly property bool particles: val("particles")
    readonly property bool mouse: val("mouse")
    readonly property bool parallax: val("parallax")
    /** Pause a scene while windows cover its monitor (WallCover). */
    readonly property bool pauseCovered: val("pauseCovered")
    /** Close live wallpapers while a game is open, for its graphics memory (WallGame). */
    readonly property bool closeForGames: val("closeForGames")

    function val(key) {
        return conf[key] !== undefined ? conf[key] : defaults[key];
    }

    /**
     * Wallpaper Engine is optional: its scenes, its items in the pickers and the Workshop tab show only while it is
     * on. Until it is switched in Settings it follows the program: on when linux-wallpaperengine is installed, so a
     * computer without it never sees any of this. wallpaper.sh and wallpaper-we.sh read the same `enabled`.
     */
    property bool installed: false
    readonly property bool enabled: conf.enabled !== undefined ? conf.enabled === true : installed
    /** The packages are Arch recipes */
    property bool canInstall: false

    function setEnabled(on) {
        const c = copy();
        c.enabled = on === true;
        commit(c);
        wallsRefresh.restart();
    }

    /** Progress of a background install or update (pillbase-pkgs.py): { key, phase, error, log } */
    property var job: ({})
    readonly property bool jobBusy: starting || ["downloading", "pulling", "building", "installing", "restarting"].indexOf(job.phase || "") >= 0
    property bool starting: false

    function jobText(key) {
        if (job.key !== key || !(jobBusy || job.phase === "failed"))
            return "";
        return job.phase === "failed" ? "Couldn't install it: " + (job.error || "see the log")
            : job.phase === "installing" ? "Installing, answer the password prompt"
            : job.phase === "building" ? "Building it here, this takes a while. You can close Settings"
            : job.phase === "restarting" ? "Starting it..." : "Downloading...";
    }

    /** Installs "engine" or "steam"; asks for the password */
    function install(key) {
        if (jobBusy || installProc.running)
            return;
        if (key === "engine" && !enabled)
            setEnabled(true);
        starting = true;
        job = { key: key, phase: "downloading" };
        installProc.key = key;
        installProc.running = true;
    }

    Process {
        id: installProc
        property string key: ""
        command: ["python3", Quickshell.env("HOME") + "/.config/hypr/scripts/pillbase-pkgs.py", "start", key]
        stdout: StdioCollector {
            onStreamFinished: {
                root.starting = false;
                let r = { ok: false };
                try {
                    r = JSON.parse(this.text);
                } catch (e) {}
                if (r.ok)
                    jobFile.reload();
                else
                    root.job = { key: installProc.key, phase: "failed", error: r.error || "the installer didn't start" };
            }
        }
    }

    FileView {
        id: jobFile
        path: root.stateDir + "/pillbase/pkg-update.json"
        watchChanges: true
        printErrors: false
        onLoaded: {
            if (root.starting)
                return;
            const was = root.job.phase || "";
            try {
                root.job = JSON.parse(jobFile.text());
            } catch (e) {
                return;
            }
            if (was.length > 0 && was !== "done" && root.job.phase === "done")
                root.detect();
        }
        onFileChanged: reload()
    }

    function detect() {
        detectProc.running = true;
    }

    Process {
        id: detectProc
        running: true
        command: ["sh", "-c", "command -v linux-wallpaperengine >/dev/null 2>&1 && echo engine; command -v makepkg >/dev/null 2>&1 && echo arch; true"]
        stdout: StdioCollector {
            onStreamFinished: {
                const had = root.installed;
                const got = this.text.split("\n");
                root.canInstall = got.indexOf("arch") >= 0;
                root.installed = got.indexOf("engine") >= 0;
                if (root.installed && !had && root.job.phase === "done") {
                    applyDelay.restart();
                    wallsRefresh.restart();
                }
            }
        }
    }

    /** The lists read the saved switch, so give it time to land */
    Timer {
        id: wallsRefresh
        interval: 500
        onTriggered: Walls.refresh()
    }

    /** [{ output, path, kind }] for every monitor, kind "scene", "video" or "still". */
    property var screens: []
    readonly property var live: screens.filter(s => s.kind === "video" || (s.kind === "scene" && enabled))
    readonly property bool anyLive: live.length > 0

    function kindOf(path) {
        if (/\/project\.json$/.test(path))
            return "scene";
        if (/\.(mp4|webm|mkv|mov)$/i.test(path))
            return "video";
        return "still";
    }

    /** Display name from the strip's snapshot, else the file or folder name. */
    function titleFor(path) {
        const e = Walls.entries;
        for (let i = 0; i < e.length; i++)
            if (e[i].path === path)
                return e[i].name;
        const parts = path.split("/");
        return kindOf(path) === "scene" ? parts[parts.length - 2] : parts[parts.length - 1];
    }

    function item(path) {
        const items = conf.items || {};
        return items[path] || {};
    }

    /** Muted on every screen that shows it. */
    function itemMuted(path) {
        const on = shownOn(path);
        return item(path).muted === true || (on.length > 0 && on.every(o => mutedOn(path, o)));
    }

    function mutedOn(path, output) {
        return Rules.isMuted(item(path), output);
    }

    function shownOn(path) {
        return live.filter(s => s.path === path && Quickshell.screens.some(sc => sc.name === s.output)).map(s => s.output);
    }

    /** Mutes the wallpaper on one screen; the same one on another keeps its own. */
    function setMutedOn(path, output, muted) {
        editItem(path, it => Rules.setMuted(it, output, muted, shownOn(path)));
    }

    function itemVolume(path) {
        const v = item(path).volume;
        return v !== undefined ? v : volume;
    }

    function hasOwnVolume(path) {
        return item(path).volume !== undefined;
    }

    /** A wallpaper's own frame rate, else the main one (Performance). */
    function itemFps(path) {
        const v = item(path).fps;
        return v !== undefined ? v : fps;
    }

    function hasOwnFps(path) {
        return item(path).fps !== undefined;
    }

    /** null clears the override. A different rate gives the wallpaper its own engine process (wallpaper.sh). */
    function setItemFps(path, v) {
        editItem(path, it => {
            if (v === null)
                delete it.fps;
            else
                it.fps = Math.round(v);
        });
    }

    function prop(path, name, fallback) {
        const p = item(path).props || {};
        return p[name] !== undefined ? p[name] : fallback;
    }

    function hasProps(path) {
        const p = item(path).props || {};
        return Object.keys(p).length > 0;
    }

    function copy() {
        return JSON.parse(JSON.stringify(conf));
    }

    function setGlobal(key, value) {
        const c = copy();
        if (value === defaults[key])
            delete c[key];
        else
            c[key] = value;
        commit(c);
    }

    function editItem(path, fn) {
        const c = copy();
        c.items = c.items || {};
        const it = c.items[path] || {};
        fn(it);
        if (it.props && Object.keys(it.props).length === 0)
            delete it.props;
        if (Object.keys(it).length === 0)
            delete c.items[path];
        else
            c.items[path] = it;
        if (Object.keys(c.items).length === 0)
            delete c.items;
        commit(c);
    }

    function setItemMuted(path, muted) {
        editItem(path, it => {
            delete it.mutedOn;
            if (muted)
                it.muted = true;
            else
                delete it.muted;
        });
    }

    /** null clears the override so the wallpaper follows the main volume again. */
    function setItemVolume(path, v) {
        editItem(path, it => {
            if (v === null)
                delete it.volume;
            else
                it.volume = Math.round(v);
        });
    }

    /** Stores an option only while it differs from the wallpaper's own default. */
    function setProp(path, name, value, shipped) {
        editItem(path, it => {
            it.props = it.props || {};
            if (String(value) === String(shipped))
                delete it.props[name];
            else
                it.props[name] = value;
        });
    }

    /**
     * Framing of a scene on its monitor (engine --zoom/--offset-x/--offset-y/--flip-h), kept in items[path].view:
     * zoom 100-400 (%), x/y -100..100 (pan inside the zoomed-in area, y up), flip (mirror), and for videos too:
     * fit ("fit" or "stretch", else it fills the screen). A key at its neutral value is dropped. A preset's own zoom/mirror (alignmentz, alignmentfliph) is the fallback the page passes in.
     */
    function viewValue(path, key, fallback) {
        const v = item(path).view || {};
        return v[key] !== undefined ? v[key] : fallback;
    }

    function hasView(path) {
        return Object.keys(item(path).view || {}).length > 0;
    }

    function setView(path, key, value, neutral) {
        editItem(path, it => {
            it.view = it.view || {};
            if (value === neutral)
                delete it.view[key];
            else
                it.view[key] = value;
            if (Object.keys(it.view).length === 0)
                delete it.view;
        });
    }

    /**
     * Live weather: a scene's own weather option (Persona 5's Sunny/Cloudy/Rainy/Snowy) can follow the shell's
     * forecast. items[path].live[name] = { map: { clear, cloudy, fog, rain, snow, storm -> option value }, shipped },
     * and props[name] holds the value for the current weather, so wallpaper.sh needs nothing new and a fresh login
     * starts on the last weather seen. A change of weather kind restarts that wallpaper once.
     */
    readonly property var weatherWords: ({
        clear: /sun|clear|fair|bright/i,
        cloudy: /cloud|overcast|grey|gray|dull/i,
        fog: /fog|mist|haze/i,
        rain: /rain|shower|drizzle|wet/i,
        snow: /snow|blizzard|winter/i,
        storm: /storm|thunder|lightning/i
    })
    /** What to show when the scene has no option for a kind of weather, nearest first. */
    readonly property var weatherFallbacks: ({
        clear: ["clear", "cloudy"],
        cloudy: ["cloudy", "fog", "clear"],
        fog: ["fog", "cloudy", "clear"],
        rain: ["rain", "storm", "cloudy"],
        snow: ["snow", "rain", "cloudy"],
        storm: ["storm", "rain", "cloudy"]
    })

    /** Option values by weather kind for a combo that is a weather picker, else null. */
    function weatherMap(opt) {
        if (!opt || opt.type !== "combo" || !/weather/i.test(opt.name + " " + opt.label))
            return null;
        const map = {};
        for (const kind in weatherWords) {
            for (let i = 0; i < opt.options.length; i++) {
                if (weatherWords[kind].test(opt.options[i].label)) {
                    map[kind] = opt.options[i].value;
                    break;
                }
            }
        }
        return map.rain !== undefined && (map.clear !== undefined || map.cloudy !== undefined) ? map : null;
    }

    function liveValue(map) {
        const chain = weatherFallbacks[Weather.categoryFor(Weather.codeNow)] || ["clear"];
        for (let i = 0; i < chain.length; i++)
            if (map[chain[i]] !== undefined)
                return map[chain[i]];
        return map.clear !== undefined ? map.clear : map.cloudy;
    }

    function isLive(path, name) {
        const l = item(path).live || {};
        return l[name] !== undefined;
    }

    function putLive(it, name, entry) {
        it.props = it.props || {};
        const v = liveValue(entry.map);
        if (String(v) === String(entry.shipped))
            delete it.props[name];
        else
            it.props[name] = v;
    }

    function setLive(path, name, map, shipped) {
        editItem(path, it => {
            it.live = it.live || {};
            it.live[name] = { map: map, shipped: shipped };
            putLive(it, name, it.live[name]);
        });
    }

    /** Back to a fixed choice; setProp then stores it. */
    function clearLive(path, name) {
        editItem(path, it => {
            if (it.live) {
                delete it.live[name];
                if (Object.keys(it.live).length === 0)
                    delete it.live;
            }
        });
    }

    /** Applies the current weather to every live option; commits (and so restarts) only what actually changed. */
    function syncLive() {
        if (!Weather.ready)
            return;
        const c = copy();
        const items = c.items || {};
        let changed = false;
        for (const path in items) {
            const it = items[path];
            for (const name in (it.live || {})) {
                const before = JSON.stringify(it.props || {});
                putLive(it, name, it.live[name]);
                if (it.props && Object.keys(it.props).length === 0)
                    delete it.props;
                if (JSON.stringify(it.props || {}) !== before)
                    changed = true;
            }
        }
        if (changed)
            commit(c);
    }

    Connections {
        target: Weather
        function onCodeNowChanged() { root.syncLive(); }
        function onReadyChanged() { root.syncLive(); }
    }

    function resetView(path) {
        editItem(path, it => delete it.view);
    }

    function resetProps(path) {
        editItem(path, it => delete it.props);
    }

    function resetItem(path) {
        editItem(path, it => {
            for (const k in it)
                delete it[k];
        });
    }

    function resetGlobals() {
        const c = copy();
        for (const k in defaults)
            delete c[k];
        commit(c);
    }

    function toggleSound() {
        setGlobal("sound", !sound);
    }

    function commit(c) {
        conf = c;
        writer.setText(JSON.stringify(c, null, 2) + "\n");
        applyDelay.restart();
    }

    FileView {
        id: confFile
        path: root.confPath
        blockLoading: true
        watchChanges: true
        printErrors: false
        onLoaded: {
            try {
                const t = confFile.text().trim();
                root.conf = t.length > 0 ? JSON.parse(t) : {};
            } catch (e) {
                root.conf = {};
            }
        }
        onFileChanged: reload()
        onLoadFailed: root.conf = {}
    }

    FileView {
        id: writer
        path: root.confPath
        atomicWrites: true
        printErrors: false
    }

    FileView {
        id: mapFile
        path: root.mapPath
        blockLoading: true
        watchChanges: true
        printErrors: false
        onLoaded: {
            const out = [];
            const lines = mapFile.text().split("\n");
            for (let i = 0; i < lines.length; i++) {
                const tab = lines[i].indexOf("\t");
                if (tab < 1)
                    continue;
                const path = lines[i].substring(tab + 1);
                out.push({ output: lines[i].substring(0, tab), path: path, kind: root.kindOf(path) });
            }
            out.sort((a, b) => a.output.localeCompare(b.output));
            root.screens = out;
        }
        onFileChanged: reload()
        onLoadFailed: root.screens = []
    }

    /**
     * Auto-mute: while another app plays sound (Spotify, a browser video, a game), the wallpapers' own audio streams are muted
     * in PipeWire, so nothing restarts or flickers. The engine's built-in automute is kept off by wallpaper.sh: it counts paused
     * streams, can't see sandboxed apps like Spotify (no process id), and would hear the other monitor's wallpaper.
     * Only streams muted here are unmuted again, so a wallpaper muted by hand in a mixer stays muted.
     */
    readonly property bool watching: sound && automute && anyLive
    property bool othersPlaying: false
    property var mutedByUs: ({})

    /** Stream names of wallpaper audio: the engine's SDL stream, and mpvpaper's (wallpaper.sh sets audio-client-name). */
    readonly property var wallNames: ["linux-wallpaperengine", "pillbase-wallpaper"]
    /** A web wallpaper's stream calls itself Chromium; only the program behind it gives it away. */
    readonly property string engineBin: "linux-wallpaperengine"
    /** Never counts as something else playing: notification blips, the shell's own sounds. */
    readonly property var ignoredRoles: ["event", "notification", "a11y", "accessibility"]
    readonly property var ignoredBins: ["quickshell", "qs", "canberra-gtk-play", "pw-play", "paplay"]

    onWatchingChanged: syncWatch()
    Component.onCompleted: Qt.callLater(syncWatch)

    function syncWatch() {
        if (watching) {
            subscribeProc.running = true;
            scanDelay.restart();
        } else {
            subscribeProc.running = false;
            othersPlaying = false;
            scanDelay.restart();
        }
    }

    /** pactl subscribe prints one line per server event; any sink-input change triggers a rescan. */
    Process {
        id: subscribeProc
        command: ["pactl", "subscribe"]
        stdout: SplitParser {
            onRead: (line) => {
                if (line.indexOf("sink-input") >= 0)
                    scanDelay.restart();
            }
        }
        onExited: if (root.watching) restartSub.restart()
    }

    Timer {
        id: restartSub
        interval: 2000
        onTriggered: if (root.watching) subscribeProc.running = true
    }

    Timer {
        id: scanDelay
        interval: 150
        onTriggered: {
            if (scanProc.running)
                scanDelay.restart();
            else
                scanProc.running = true;
        }
    }

    /** Gaps between songs or a quick pause shouldn't blast the wallpaper back in, so unmuting waits a moment. */
    Timer {
        id: unmuteDelay
        interval: 2500
        onTriggered: root.applyMute(false)
    }

    Process {
        id: scanProc
        command: ["pactl", "-f", "json", "list", "sink-inputs"]
        stdout: StdioCollector {
            onStreamFinished: {
                let list = [];
                try {
                    list = JSON.parse(this.text);
                } catch (e) {
                    return;
                }
                const walls = [];
                let others = false;
                const seen = {};
                for (let i = 0; i < list.length; i++) {
                    const si = list[i];
                    const p = si.properties || {};
                    const bin = String(p["application.process.binary"] || "");
                    const name = String(p["application.name"] || p["node.name"] || "");
                    if (root.wallNames.indexOf(name) >= 0 || bin === root.engineBin) {
                        const key = String(si.index);
                        seen[key] = true;
                        /*
                         * WirePlumber restores a stream's last mute state per application name, so after an auto-mute
                         * every new wallpaper stream (a respawn, another monitor) starts muted, and nothing unmuted
                         * it because we hadn't muted it. A wallpaper stream that is already muted when first seen is
                         * taken as ours: it is unmuted once nothing else plays.
                         */
                        if (!root.seenWalls[key] && si.mute)
                            root.mutedByUs[key] = true;
                        if (!si.mute || root.mutedByUs[key])
                            walls.push(si.index);
                        continue;
                    }
                    if (si.corked || si.mute)
                        continue;
                    /*
                     * The far end of a filter or a loopback, like the pill's own equaliser: it only passes on what others
                     * play, the wallpaper included, so counting it kept the wallpaper muted for good. The apps behind
                     * it have streams of their own.
                     */
                    if (p["node.link-group"])
                        continue;
                    if (root.ignoredBins.indexOf(bin) >= 0 || root.ignoredRoles.indexOf(String(p["media.role"] || "").toLowerCase()) >= 0)
                        continue;
                    others = true;
                }
                root.seenWalls = seen;
                root.wallStreams = walls;
                root.othersPlaying = root.watching && others;
                if (root.othersPlaying) {
                    unmuteDelay.stop();
                    root.applyMute(true);
                } else if (Object.keys(root.mutedByUs).length > 0) {
                    if (root.watching)
                        unmuteDelay.restart();
                    else
                        root.applyMute(false);
                }
            }
        }
    }

    property var wallStreams: []
    /** wallpaper stream indexes seen by the last scan (a stream muted when first seen is a restored mute) */
    property var seenWalls: ({})

    function applyMute(on) {
        const next = {};
        const cmds = [];
        if (on) {
            for (let i = 0; i < wallStreams.length; i++) {
                const idx = String(wallStreams[i]);
                next[idx] = true;
                if (!mutedByUs[idx])
                    cmds.push("pactl set-sink-input-mute " + idx + " 1");
            }
        } else {
            for (const idx in mutedByUs)
                cmds.push("pactl set-sink-input-mute " + idx + " 0");
        }
        mutedByUs = next;
        if (cmds.length > 0)
            Quickshell.execDetached(["sh", "-c", cmds.join("; ") + " 2>/dev/null; true"]);
    }

    /** Coalesces a burst of changes (a toggle, then a slider) into one respawn. */
    Timer {
        id: applyDelay
        interval: 350
        onTriggered: {
            if (applyProc.running)
                root.applyAgain = true;
            else
                applyProc.running = true;
        }
    }

    property bool applyAgain: false

    Process {
        id: applyProc
        command: ["bash", root.setScript, "media"]
        onExited: {
            if (root.applyAgain) {
                root.applyAgain = false;
                applyProc.running = true;
            }
        }
    }
}
