//@ pragma UseQApplication
//@ pragma Env QT_QPA_PLATFORMTHEME=
//@ pragma IconTheme Papirus-Dark
// Each window would keep a screen-sized depth and stencil buffer. Only a clip turned at an odd angle needs one, and nothing here has that.
//@ pragma Env QSG_NO_DEPTH_BUFFER=1
//@ pragma Env QSG_NO_STENCIL_BUFFER=1
// The sheet small images share, 16 MB at its usual 2048.
//@ pragma Env QSG_ATLAS_WIDTH=1024
//@ pragma Env QSG_ATLAS_HEIGHT=1024

import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import "Singletons"
import "App"

/**
 * Washi pill top shell with one Overlay layer per monitor, masked to the pill rect while collapsed so the rest of the screen clicks through.
 */
ShellRoot {
    id: root

    /**
     * Heartbeat for watchdog.sh, which restarts this shell when it stops beating.
     */
    FileView {
        id: heartbeat
        path: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/pillbase-pill-alive"
        printErrors: false
        blockLoading: false
    }
    Timer {
        interval: 2000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: heartbeat.setText(String(Date.now()))
    }

    /** Settings saved under the old Ricelin names, when an updater from before the rename started this shell: move them, then start again with them. */
    Process {
        running: true
        command: ["sh", Quickshell.env("HOME") + "/.config/hypr/scripts/migrate-names.sh"]
        onExited: code => {
            if (code === 10)
                Quickshell.execDetached(["setsid", "-f", "sh", Quickshell.env("HOME") + "/.config/hypr/scripts/pillbase", "restart", "pill"]);
        }
    }

    property string openMon: ""
    property string openSurface: ""
    property string peekMon: ""

    function refresh() {
        Hyprland.refreshMonitors();
        Hyprland.refreshWorkspaces();
        Hyprland.refreshToplevels();
    }

    Component.onCompleted: {
        refresh();
        Devices.restore();
        Devices.detect();
        NightLight.restore();
        void GameMode.active;
        void Sound.eq;
    }

    /**
     * Shows a one-shot toast after an update relaunch, delayed so the notification server owns the bus first.
     */
    Timer {
        interval: 2500
        running: true
        onTriggered: updatedToast.running = true
    }
    Process {
        id: updatedToast
        command: ["sh", "-c",
            "m=\"${XDG_STATE_HOME:-$HOME/.local/state}/pillbase/updated\"; [ -f \"$m\" ] || exit 0; "
            + "b=$(cat \"$m\"); rm -f \"$m\"; "
            + "gdbus call --session --dest org.freedesktop.Notifications "
            + "--object-path /org/freedesktop/Notifications "
            + "--method org.freedesktop.Notifications.Notify "
            + "Pillbase 0 '' 'Pillbase updated' \"$b\" '[]' '{}' 5000 >/dev/null 2>&1"]
    }

    /**
     * hypridle ignores the Wayland IdleInhibitor, so a logind idle inhibitor is held while keep-awake is on. pdeathsig: a
     * crashed shell must not leave one behind that the switch no longer reaches.
     */
    Process {
        running: Flags.keepAwake
        command: ["setpriv", "--pdeathsig", "TERM", "systemd-inhibit", "--what=idle:sleep", "--who=Pillbase",
                  "--why=keep awake", "--mode=block", "sleep", "infinity"]
    }

    /**
     * Only these events can change what the pill shows, since each model refresh costs three Hyprland IPC round-trips.
     */
    readonly property var refreshEvents: ({
        workspace: true, workspacev2: true,
        createworkspace: true, createworkspacev2: true,
        destroyworkspace: true, destroyworkspacev2: true,
        moveworkspace: true, moveworkspacev2: true,
        renameworkspace: true, activespecial: true,
        focusedmon: true, focusedmonv2: true,
        openwindow: true, closewindow: true,
        movewindow: true, movewindowv2: true,
        fullscreen: true,
        monitoradded: true, monitoraddedv2: true, monitorremoved: true
    })

    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (root.refreshEvents[event.name])
                root.refresh();
        }
    }

    /** Creates the wallpaper-cycling singleton at startup (singletons are lazy), so its timer runs without opening its page. */
    readonly property bool wallCycleRunning: Flags.wallCycle && WallCycle.canCycle
    /** Same for the covered-wallpaper pause, which must watch windows from login on. */
    readonly property bool wallCoverRunning: WallCover.enabled
    /** Same for the power profile, whose saver-on-unplug watcher has to run without the battery surface open. */
    readonly property bool powerModeRunning: PowerMode.available
    /** Same for files sent over Tailscale: the listener has to run with every window closed. */
    readonly property bool taildropListening: Taildrop.listening
    /** Same for unloading AI models when a game opens. */
    readonly property bool gameModelsWatching: GameModels.watching
    readonly property bool wallGameWatching: WallGame.watching
    /** Same for which wallpaper is heard. */
    readonly property bool wallSoundWatching: WallSound.watching
    /** Same for the check after system updates, which waits for pacman in the background. */
    readonly property bool updateGuardWatching: UpdateGuard.watching

    /**
     * Settings surfaces open as pages of the settings window; an empty page keeps the window where it is, or starts on Pill.
     */
    readonly property var appRoutes: ({
        settings: "", appearance: "appearance", fontpicker: "appearance", look: "windows",
        connections: "connections", sendfile: "connections:Tailscale", display: "display", input: "input", animation: "animation", keybinds: "keybinds",
        workspaces: "workspaces", stash: "workspaces", spaceapps: "workspaces",
        idlelock: "idlelock", users: "users", updates: "updates", weather: "weather", ai: "ai", dictation: "dictation", vocab: "dictation:Vocabulary", livewall: "wallpaper:Live", wallcycle: "wallpaper:Cycling", wallpick: "wallpaper:Pick", workshop: "wallpaper:Workshop"
    })
    property string appPage: ""

    function openApp(page) {
        root.dismiss();
        root.appPage = page;
        if (appLoader.item)
            appLoader.item.present(page);
        else
            appLoader.active = true;
    }

    /** The settings window: built on first open, dropped again when it closes. */
    LazyLoader {
        id: appLoader
        onItemChanged: if (item) item.present(root.appPage)

        AppWindow {
            onDismissed: Qt.callLater(() => appLoader.active = false)
        }
    }

    /**
     * An empty monitor resolves to the focused one here so keybind scripts skip their own hyprctl+jq lookup.
     */
    function toggleSurface(mon, surface) {
        // switched off: its key leads to the switch
        if (surface === "askai" && !Flags.askAi)
            surface = "ai";
        if (root.appRoutes[surface] !== undefined) {
            root.openApp(root.appRoutes[surface]);
            return;
        }
        if (!mon || mon.length === 0)
            mon = Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : "";
        if (root.openMon === mon && root.openSurface === surface) {
            root.dismiss();
            return;
        }
        root.onlyOpen(mon);
        root.openMon = mon;
        root.openSurface = surface;
    }

    function close() {
        root.openMon = "";
        root.openSurface = "";
    }

    /** Closes whatever is open on any monitor, down to the resting pill. */
    function dismiss() {
        for (const o of overlays.instances)
            o.dismiss();
    }

    /**
     * Only one monitor's pill can have the keyboard: two would leave it with neither once the last one closes. The new one asks
     * for it a moment after the old one let go, because Hyprland gives it to neither when both happen at once.
     */
    function onlyOpen(mon) {
        for (const o of overlays.instances) {
            if (o.modelData.name !== mon && o.takesKeys) {
                keysHandover.restart();
                o.dismiss();
            }
        }
    }
    Timer {
        id: keysHandover
        interval: 60
    }

    /**
     * Closes on a click beside the pill. Hyprland gives the keyboard back to the window that had it and looks under the mouse only
     * when that moves, so it is told to look: the window clicked on is the one wanted.
     */
    function clickAway() {
        root.dismiss();
        lookUnder.restart();
    }
    Timer {
        id: lookUnder
        interval: 60
        onTriggered: Hyprland.dispatch("(function() local p = hl.get_cursor_pos() return hl.dsp.cursor.move({ x = p.x, y = p.y }) end)()")
    }

    function peek(mon) {
        root.peekMon = root.peekMon === mon ? "" : mon;
    }

    /** The monitor whose hidden pill shows while its key (HoldKey) is held. Not a peek: that one pins the pill open. */
    property string revealMon: ""
    GlobalShortcut {
        appid: "quickshell"
        name: "reveal"
        description: "Show a hidden pill while held"
        onPressed: if ((root.keysMode || (Flags.pillHideSuper && Flags.pillAutoHide)) && !Flags.gameMode) revealWait.restart()
        onReleased: {
            revealWait.stop();
            root.revealMon = "";
        }
    }
    /** Keyboard only: the held key opens the pill, and then has the arrows and Enter (modules/pill-keys.lua). */
    readonly property bool keysMode: Flags.expandMode === "keys"
    property Pill keysPill: null
    onKeysPillChanged: Hyprland.dispatch("function() if pill_keys then pill_keys(" + (keysPill !== null) + ", \"" + HoldKey.mods + "\") end end")
    GlobalShortcut {
        appid: "quickshell"
        name: "pillLeft"
        description: "Previous icon in the open pill"
        onPressed: if (root.keysPill) root.keysPill.pickStep(-1)
    }
    GlobalShortcut {
        appid: "quickshell"
        name: "pillRight"
        description: "Next icon in the open pill"
        onPressed: if (root.keysPill) root.keysPill.pickStep(1)
    }
    GlobalShortcut {
        appid: "quickshell"
        name: "pillEnter"
        description: "Open the chosen icon in the open pill"
        onPressed: if (root.keysPill) root.keysPill.pickEnter()
    }
    /** Going through the workspaces with the key kept down is not a wish for the pill. */
    Connections {
        target: Hyprland
        enabled: root.keysMode && revealWait.running
        function onRawEvent(event) {
            if (["workspacev2", "focusedmon", "activespecial", "submap"].indexOf(event.name) >= 0)
                revealWait.stop();
        }
    }
    /** Long enough that a shortcut on the same key doesn't flash the pill. */
    Timer {
        id: revealWait
        interval: 250
        onTriggered: root.revealMon = Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : ""
    }
    /** In case the release never arrives, as when the screen locks with the key down. */
    Timer {
        interval: 15000
        running: root.revealMon.length > 0
        onTriggered: root.revealMon = ""
    }

    Process {
        id: awakeNote
    }

    /** Dictation without the bind: `qs -c pill ipc call dictate press` / `release` / `cancel`. */
    IpcHandler {
        target: "dictate"
        function press(): void { Dictate.press(); }
        function release(): void { Dictate.release(); }
        function cancel(): void { Dictate.cancel(); }
    }

    IpcHandler {
        target: "pill"
        function mixer(mon: string): void { root.toggleSurface(mon, "mixer"); }
        function sound(mon: string): void { root.toggleSurface(mon, "sound"); }
        function eq(): void { Sound.setEq(!Sound.eq); }
        function eqMode(name: string): void { Sound.pick(name); }
        function micFilter(): void { Sound.setDenoise(!Sound.denoise); }
        function calendar(mon: string): void { root.toggleSurface(mon, "calendar"); }
        function launcher(mon: string): void { root.toggleSurface(mon, "launcher"); }
        function power(mon: string): void { root.toggleSurface(mon, "power"); }
        function link(mon: string): void { root.toggleSurface(mon, "link"); }
        function battery(mon: string): void { root.toggleSurface(mon, "battery"); }
        function settings(mon: string): void { root.toggleSurface(mon, "settings"); }
        function keybinds(mon: string): void { root.toggleSurface(mon, "keybinds"); }
        /** Settings on the Connections page; `tab` is Network, Bluetooth, Tailscale or empty. */
        function connections(tab: string): void { root.openApp(tab.length > 0 ? "connections:" + tab : "connections"); }
        function recorder(mon: string): void { root.toggleSurface(mon, "recorder"); }

        /**
         * SUPER+D quick record that stops, cancels or dismisses whatever is running, else opens the source chooser on `mon` only.
         */
        function quickRecord(mon: string): void {
            if (ScreenRec.recording) {
                ScreenRec.stop();
            } else if (ScreenRec.counting) {
                ScreenRec.cancel();
            } else if (ScreenRec.quickChoosing) {
                ScreenRec.quickChoosing = false;
                ScreenRec.quickScreenChoosing = false;
            } else {
                ScreenRec.quickMon = mon;
                ScreenRec.quickScreenChoosing = false;
                ScreenRec.quickChoosing = true;
            }
        }
        function gameMode(mon: string): void { Flags.gameMode = !Flags.gameMode; }
        /** Turns pill auto-hide on or off, keeping which pills hide. */
        function autoHide(): void { Screens.toggleHide(); }
        /** Turns auto-hide on or off for one output's pill. */
        function autoHideOn(mon: string): void { Screens.setHide(mon, !Screens.hidesOn(mon)); }
        function keepAwake(mon: string): void {
            Flags.keepAwake = !Flags.keepAwake;
            awakeNote.command = ["notify-send", "-a", "Pillbase", "-t", "2500",
                Flags.keepAwake ? "Keep awake on" : "Keep awake off",
                Flags.keepAwake ? "Screen won't lock, blank or sleep" : "Normal lock and sleep restored"];
            awakeNote.running = true;
        }
        function sysmon(mon: string): void { root.toggleSurface(mon, "sysmon"); }
        function autoHideMenu(mon: string): void { root.toggleSurface(mon, "autohide"); }
        /** Every workspace as a small screen with its windows in place. */
        function wsmap(mon: string): void { root.toggleSurface(mon, "wsmap"); }
        function clipboard(mon: string): void { root.toggleSurface(mon, "clipboard"); }
        /** Ask AI about the text highlighted in the focused window. */
        function askai(mon: string): void { root.toggleSurface(mon, "askai"); }
        /** Pick an area of the screen and read it in your own language. */
        function translate(mon: string): void {
            if (!Flags.askAi) {
                root.toggleSurface(mon, "askai");
                return;
            }
            root.dismiss();
            TextAi.look("translate");
        }
        /** Ask AI about a picture: "region" picks a part of the screen, "copied" takes the copied one. */
        function askLook(what: string): void {
            if (!Flags.askAi) {
                root.toggleSurface("", "askai");
                return;
            }
            if (what === "copied" && root.openSurface !== "askai")
                root.toggleSurface("", "askai");
            else if (what === "region")
                root.dismiss();
            TextAi.look(what === "copied" ? "copied" : "region");
        }
        function wallpaper(mon: string): void { root.toggleSurface(mon, "wallpaper"); }
        function liveWall(mon: string): void { root.toggleSurface(mon, "livewall"); }
        function wallCycle(mon: string): void { root.toggleSurface(mon, "wallcycle"); }
        function wallPick(mon: string): void { root.toggleSurface(mon, "wallpick"); }
        function workshop(mon: string): void { root.toggleSurface(mon, "workshop"); }
        /** Wallpaper cycling: swap to the next pick from the pool now. */
        function wallNext(): void { WallCycle.next(); }
        function wallSound(mon: string): void { WallEngine.toggleSound(); }
        function media(mon: string): void {
            if (Players.list.length > 0)
                root.toggleSurface(mon, "media");
        }
        function peek(mon: string): void { root.peek(mon); }
        function timer(minutes: int): void { minutes > 0 ? Countdown.start(minutes * 60) : Countdown.cancel(); }
        function hide(): void { root.dismiss(); }

        /**
         * Quick screenshot > Pin: floats a screenshot above every window. geom is "x,y wxh" in global logical
         * pixels: with a size the pin lands exactly there; "x,y 0x0" or empty centres it, at the image's own size, on the screen holding x,y.
         */
        function pin(path: string, geom: string): void { root.addPin(path, geom); }
        /** Quick screenshot > Rename: asks for the file's new name on the focused monitor. */
        function renameShot(path: string): void {
            ScreenRec.renamePath = path;
            if (root.openSurface !== "shotrename")
                root.toggleSurface("", "shotrename");
        }
        /** Drops every pinned screenshot. */
        function unpinAll(): void { root.pins = []; }

        /** Opens any surface by name, settings sub-pages included; dev and scripting door. */
        function page(mon: string, name: string): void { root.toggleSurface(mon, name); }

        /**
         * SUPER+M minimize toggle halves, which target the window by address so they act on the one pressed on and not whatever is active afterwards.
         */
        function minimizeWindow(addr: string): void {
            Hyprland.dispatch('hl.dsp.window.move({ workspace = "special:minimized", follow = false, window = "address:' + addr + '" })');
        }
        function restoreWindow(arg: string): void {
            var p = arg.split("|");
            if (p.length < 2 || p[0].length === 0)
                return;
            Hyprland.dispatch('hl.dsp.window.move({ workspace = ' + p[1] + ', window = "address:' + p[0] + '" })');
        }
    }

    /**
     * Pinned screenshots, one top-layer window each (PinShot.qml).
     */
    property var pins: []
    property int nextPinId: 1
    function addPin(path, geom) {
        if (!path || !path.length)
            return;
        const m = /^(-?\d+),(-?\d+) (\d+)x(\d+)$/.exec((geom || "").trim());
        const p = { id: root.nextPinId++, path: path,
            x: m ? Number(m[1]) : 0, y: m ? Number(m[2]) : 0,
            w: m ? Number(m[3]) : 0, h: m ? Number(m[4]) : 0 };
        root.pins = root.pins.concat([p]);
    }
    Variants {
        model: root.pins
        PinShot {
            onClosed: pinId => root.pins = root.pins.filter(p => p.id !== pinId)
        }
    }

    /** What an app may see when it asks to share the screen. */
    SharePicker {
        id: sharePicker
        onOpening: root.dismiss()
    }

    /** Quickshell looks for the apps when first asked, so ask before the launcher needs them. */
    Timer {
        interval: 2000
        running: true
        onTriggered: DesktopEntries.applications
    }

    Variants {
        id: overlays
        model: Quickshell.screens

        PanelWindow {
            id: overlay
            required property var modelData
            readonly property real s: modelData ? (Math.min(modelData.width, modelData.height) / 1080) * (Screens.isAlt(modelData.name) && Flags.uiScale2 > 0 ? Flags.uiScale2 : Flags.uiScale) : 1
            readonly property bool alt: modelData ? Screens.isAlt(modelData.name) : false
            readonly property real topGap: 8 * (alt && Flags.topGap2 >= 0 ? Flags.topGap2 : Flags.topGap) * s
            readonly property string surface: root.openMon === modelData.name ? root.openSurface : ""
            readonly property bool surfaceOpen: surface.length > 0
            readonly property bool modal: surfaceOpen || pill.held || pill.quickChoosing || pill.replying
            /** Something here was opened on purpose and has the keyboard, so that Escape closes it and stays away from the window below. */
            readonly property bool takesKeys: surfaceOpen || pill.quickChoosing || pill.replying || clickedOpen
            readonly property bool clickedOpen: pill.clickedOpen
            /** Another monitor's pill has something open, which a click here closes. What closes as the mouse leaves doesn't count. */
            readonly property bool openElsewhere: overlays.instances.some(o => o !== overlay && o.modal && o.takesKeys)

            function dismiss() {
                if (surfaceOpen)
                    root.close();
                if (pill.quickChoosing) {
                    ScreenRec.quickChoosing = false;
                    ScreenRec.quickScreenChoosing = false;
                }
                if (pill.replying)
                    Notifs.endReply();
                if (root.peekMon === modelData.name)
                    root.peekMon = "";
                pill.fold();
            }

            /**
             * True while this monitor's workspace has a fullscreen client, which retracts the pill and makes the layer click-through.
             */
            readonly property var hyprMon: Hyprland.monitorFor(modelData)
            readonly property bool monFullscreen: {
                const ws = hyprMon ? hyprMon.activeWorkspace : null;
                return ws && ws.lastIpcObject ? !!ws.lastIpcObject.hasfullscreen : false;
            }
            readonly property bool summoned: modal || root.peekMon === modelData.name
            /** Fullscreen with nothing called up: hidden, or only passing through, and never in the way of a click. */
            readonly property bool fullscreenQuiet: monFullscreen && !summoned
            onFullscreenQuietChanged: if (!fullscreenQuiet) pill.osdOver = false

            /** The fullscreen window is a game, or game mode says so for one that can't be told apart. */
            readonly property bool gameOver: {
                if (Flags.gameMode)
                    return true;
                const ws = hyprMon ? hyprMon.activeWorkspace : null;
                return !!ws && ws.toplevels.values.some(t => t.lastIpcObject && t.lastIpcObject.fullscreen > 0 && GameModels.isGame(t.lastIpcObject));
            }
            /**
             * A volume or brightness change shows over the fullscreen window, and nothing else does. Games are left alone
             * unless asked for: a layer on top can cost them tearing and direct scanout.
             */
            readonly property bool levelOver: fullscreenQuiet && pill.osdActive && (pill.osdKind === "volume" || pill.osdKind === "brightness")
                && (Flags.osdFullscreen === "all" || (Flags.osdFullscreen === "apps" && !gameOver))
            onLevelOverChanged: {
                if (levelOver)
                    pill.arriveOver();
                else if (pill.opacity === 0)
                    pill.osdOver = false;
            }

            /**
             * Auto-hide (burn-in care): after a quiet spell at rest the pill collapses to a thin line and windows grow
             * into its band, like a dynamic island. Anything that needs the pill (hover, a toast, the OSD, an open
             * surface, a pin) brings it back and restarts the wait. A recording shows on the line, so it only keeps the pill
             * out when there is no line.
             */
            /**
             * The toast exemption (also automatic OSDs: Spotify's track change, battery) is inlined, not a separate property: with an intermediate, pillBusy could re-evaluate
             * before it on a mode change, read a stale false, and un-collapse the pill for a frame. The reset is deferred
             * for the same reason, so only a busy state that survives the binding pass brings the pill back.
             */
            readonly property bool pillBusy: modal || (pill.hovered && !(root.keysMode && (pill.mode === "rest" || pill.heldOpen))) || pill.held || (ScreenRec.recording && !Flags.pillHideLine)
                || (Dictate.active && Dictate.mon === pill.screenName)
                || (pill.mode !== "rest" && !(pill.heldOpen && pill.mode === "hover") && !pill.osdOver && !((pill.mode === "toast"
                        || (pill.mode === "osd" && (pill.osdKind === "track" || pill.osdKind === "battery")))
                    && idleCollapsed && !Flags.pillHideToasts
                    && !(pill.mode === "toast" && ScreenRec.toastDue && Notifs.popups.some(n => n && n.appName === "Screenshot"))))
            /** Auto-hide applies here: the master is on and this screen is not in Flags.pillHideSkip. */
            readonly property bool hideHere: Screens.hidesOn(modelData.name)
            onHideHereChanged: if (!hideHere) idleCollapsed = false
            property bool idleCollapsed: false
            /** A pill that hides anyway is not wanted in a screenshot either. */
            Connections {
                target: ScreenRec
                function onShootingChanged() {
                    if (ScreenRec.shooting && overlay.hideHere)
                        overlay.idleCollapsed = true;
                }
            }
            onPillBusyChanged: if (pillBusy) Qt.callLater(() => { if (overlay.pillBusy) overlay.idleCollapsed = false; })
            Timer {
                interval: Math.max(1, Flags.pillHideDelay) * 1000
                running: overlay.hideHere && !overlay.pillBusy && !overlay.idleCollapsed
                onTriggered: overlay.idleCollapsed = true
            }
            /** Folded away; `autoHidden` leaves out the while Super shows it, when windows stay where they are. */
            readonly property bool folded: hideHere && idleCollapsed && !summoned && !monFullscreen
            readonly property bool autoHidden: folded && root.revealMon !== modelData.name
            /** The pill has the arrow keys: open under Super, with nothing else in its place. */
            readonly property bool steered: pill.heldOpen && pill.mode === "hover"
            onSteeredChanged: {
                if (steered)
                    root.keysPill = pill;
                else if (root.keysPill === pill)
                    root.keysPill = null;
            }
            readonly property bool pillHidden: (fullscreenQuiet && !levelOver) || autoHidden

            /** The collapsed line: what stays lit while hidden, and the strip to hover to bring the pill back. */
            readonly property real lineH: Math.max(2, Math.round(3 * s))
            readonly property real lineReserve: Flags.pillHideLine ? lineH + Math.round(3 * s) : 0

            /** What the line has to say for as long as it lasts; a notification only lights it once, on top of this. */
            readonly property bool lineShown: autoHidden && Flags.pillHideLine
            readonly property string lineSignal: ScreenRec.recording ? "recording" : Battery.present && Battery.low ? "battery" : ""

            /** Pixel shift: a small random offset every few minutes, applied to the pill and the line alike. */
            property real shiftX: 0
            property real shiftY: 0
            Timer {
                interval: 4 * 60 * 1000
                repeat: true
                running: Flags.pillPixelShift
                onTriggered: {
                    overlay.shiftX = Math.round((Math.random() * 2 - 1) * 6 * overlay.s);
                    overlay.shiftY = Math.round(Math.random() * 2 * overlay.s);
                }
            }
            Connections {
                target: Flags
                function onPillPixelShiftChanged() { if (!Flags.pillPixelShift) { overlay.shiftX = 0; overlay.shiftY = 0; } }
            }

            onMonFullscreenChanged: if (monFullscreen) {
                if (root.openMon === modelData.name) root.close();
                if (root.peekMon === modelData.name) root.peekMon = "";
                pill.pinned = false;
                if (pill.replying) Notifs.endReply();
                // a game starting here needs the keys that a pill left open on another monitor holds
                for (const o of overlays.instances)
                    if (o.clickedOpen) o.dismiss();
            }

            /** Trimming the reserved band below the pill's bottom lets windows climb, so App gap sets the pill-to-window air without touching the desktop gaps_out. */
            readonly property real reservedH: Math.max(0, pill.restH + topGap - 12 * (1 - (alt && Flags.appGap2 >= 0 ? Flags.appGap2 : Flags.appGap)) * s)

            screen: modelData
            color: "transparent"
            exclusionMode: ExclusionMode.Normal
            exclusiveZone: Flags.gameMode ? 34 * s : folded ? lineReserve : reservedH
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: takesKeys && !keysHandover.running ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
            WlrLayershell.namespace: "pill"

            anchors { top: true; left: true; right: true }
            /**
             * Always screen tall: a layer resize shows the old buffer stretched into the new size for one frame, which flickered every open and close.
             */
            implicitHeight: modelData.height

            mask: modal || openElsewhere ? fullRegion : autoHidden ? lineRegion : (fullscreenQuiet || pillHidden ? hiddenRegion : pillRegion)
            Region { id: hiddenRegion }
            /** Hover strip while auto-hidden: the line's width, from the screen edge down past the line. */
            Region {
                id: lineRegion
                x: hideLine.x - 8 * overlay.s
                y: 0
                width: hideLine.width + 16 * overlay.s
                height: overlay.lineReserve + 6 * overlay.s
            }
            Region {
                id: pillRegion
                readonly property real baseW: Math.max(pill.width, pill.targetW)
                x: slot.x + pill.x + (pill.width - baseW) / 2
                readonly property real top: slot.y + pill.y
                y: overlay.hideHere ? 0 : top
                width: baseW + pill.inputPadRight
                height: Math.max(pill.height, pill.targetH) + (overlay.hideHere ? top : 0)
            }
            Region {
                id: fullRegion
                width: overlay.width
                height: overlay.height
            }

            IdleInhibitor { window: overlay; enabled: Flags.keepAwake }

            MouseArea {
                anchors.fill: parent
                enabled: overlay.modal || overlay.openElsewhere
                acceptedButtons: Qt.AllButtons
                onPressed: (mouse) => {
                    if (overlay.surfaceOpen) {
                        var inside = mouse.x >= pillRegion.x && mouse.x <= pillRegion.x + pillRegion.width
                            && mouse.y >= pillRegion.y && mouse.y <= pillRegion.y + pillRegion.height;
                        if (!inside)
                            root.clickAway();
                        else if (mouse.y <= pillRegion.y + 40 * pill.s) {
                            // back to the pill under the mouse, not all the way to rest
                            const open = pill.hoverLatch;
                            pill.surfaceBack();
                            pill.hoverLatch = open;
                        }
                    } else {
                        root.clickAway();
                    }
                }
            }

            FocusScope {
                id: focusScope
                anchors.fill: parent
                focus: overlay.takesKeys

                /**
                 * Hyprland can leave the pointer on this layer when a panel closes and the mask shrinks away from under it, until the
                 * mouse next moves. So the pill asks where it is on closing, or it would stay open meanwhile. The same goes for a
                 * toast that leaves from under it, answered by keyboard.
                 */
                HoverHandler {
                    id: hover
                    function overPill() {
                        const x = point.position.x - (slot.x + pill.x + pill.width / 2), y = point.position.y;
                        return x >= -pill.targetW / 2 && x <= pill.targetW / 2 + pill.inputPadRight
                            && y >= pillRegion.y && y <= pillRegion.top + pill.targetH;
                    }
                    // with something open on another monitor this layer covers its screen, and only the pill itself counts
                    onHoveredChanged: pill.hovered = hovered && (!overlay.openElsewhere || overPill())
                    onPointChanged: {
                        if (hovered && !pill.hovered && overPill())
                            pill.hovered = true;
                        else if (pill.hovered && overlay.openElsewhere && !overlay.modal && !overPill())
                            pill.hovered = false;
                    }
                    function recheck() {
                        if (!overlay.modal && !overPill())
                            pill.hovered = false;
                    }
                }
                Connections {
                    target: overlay
                    function onModalChanged() {
                        Qt.callLater(hover.recheck);
                        overlay.modal ? lookAgain.stop() : lookAgain.restart();
                    }
                    function onOpenElsewhereChanged() { Qt.callLater(hover.recheck); }
                }
                /**
                 * A mouse that comes to a stop on the pill in the instant something closes goes unnoticed: Hyprland loses that last
                 * movement and sends nothing until the next. So the pill asks where the mouse is, once, just after closing.
                 */
                Timer {
                    id: lookAgain
                    interval: 150
                    onTriggered: if (!pill.hovered && !overlay.pillHidden) whereMouse.running = true
                }
                Process {
                    id: whereMouse
                    command: ["hyprctl", "cursorpos"]
                    stdout: StdioCollector {
                        onStreamFinished: {
                            const at = text.split(",").map(Number);
                            const x = at[0] - overlay.modelData.x - slot.x - pill.x, y = at[1] - overlay.modelData.y - slot.y - pill.y;
                            if (x >= 0 && x <= pill.width && y >= 0 && y <= pill.height && !overlay.modal && !overlay.pillHidden)
                                pill.hovered = true;
                        }
                    }
                }
                Connections {
                    target: pill
                    function onToastActiveChanged() { if (!pill.toastActive) Qt.callLater(hover.recheck); }
                }
                Keys.onPressed: (e) => {
                    if (e.key === Qt.Key_Escape) {
                        if (overlay.surfaceOpen)
                            pill.surfaceBack();
                        else
                            overlay.dismiss();
                        e.accepted = true;
                        return;
                    }
                    e.accepted = pill.current !== null && pill.current.handleKey(e) === true;
                }
                Keys.onReleased: (e) => {
                    e.accepted = pill.current !== null && pill.current.handleRelease(e) === true;
                }

                /** A file carried to the line brings the pill down to take it. */
                DropArea {
                    x: lineRegion.x
                    width: lineRegion.width
                    height: lineRegion.height
                    enabled: overlay.autoHidden && !Cliphist.dragging
                    keys: ["text/uri-list"]
                    onEntered: overlay.idleCollapsed = false
                }

                Item {
                    id: hideLine
                    width: Math.round(pill.restW * 0.45)
                    height: overlay.lineH
                    x: (parent.width - width) / 2 + overlay.shiftX
                    y: Math.round((overlay.lineReserve - height) / 2) + overlay.shiftY
                    visible: opacity > 0
                    opacity: overlay.lineShown ? 1 : 0
                    Behavior on opacity {
                        NumberAnimation {
                            duration: Motion.morph
                            easing.type: Motion.easeMorph
                            easing.bezierCurve: Motion.morphCurve
                        }
                    }

                    /** One rise and fall, then dark again: burn-in care, and nothing is redrawn in between. */
                    function shine(color: color, peak: real): void {
                        light.stop();
                        lit.color = color;
                        rise.to = peak;
                        light.start();
                    }

                    Rectangle {
                        objectName: "hideLine"
                        anchors.fill: parent
                        radius: height / 2
                        color: overlay.lineSignal.length > 0 ? Theme.danger : Theme.cream
                        opacity: 0.45
                        Behavior on color { ColorAnimation { duration: Motion.standard } }
                    }
                    Rectangle {
                        id: lit
                        objectName: "hideLineLight"
                        anchors.fill: parent
                        radius: height / 2
                        opacity: 0
                    }
                    SequentialAnimation {
                        id: light
                        NumberAnimation { id: rise; target: lit; property: "opacity"; duration: Motion.standard; easing.type: Motion.easeStandard }
                        NumberAnimation { target: lit; property: "opacity"; to: 0; duration: Motion.heat; easing.type: Easing.InOutQuad }
                    }
                    /** The recording pulse. With reduced motion the line only stays red. */
                    Timer {
                        interval: 4000
                        repeat: true
                        triggeredOnStart: true
                        running: overlay.lineShown && overlay.lineSignal === "recording" && !Motion.calm
                        onTriggered: if (!light.running) hideLine.shine(Theme.danger, 0.75)
                    }
                    /** `flash` is only set for what may pop up, so do not disturb and muted apps stay dark. */
                    Connections {
                        target: Notifs
                        enabled: overlay.lineShown && !Flags.pillHideToasts
                        function onFlashChanged() { if (Notifs.flash) hideLine.shine(Theme.bright, 0.9); }
                    }
                }

                /**
                 * While a toast is dragged the slot becomes a soft-edged mask in the padding outside the pill, so an unmoved pill is never faded.
                 */
                Item {
                    id: slot
                    readonly property real pad: 56 * overlay.s
                    readonly property bool swiping: pill.swipeX !== 0 || pill.swipeY !== 0
                    anchors.top: parent.top
                    anchors.topMargin: (pill.mode === "game" ? 0 : overlay.topGap) - pad + overlay.shiftY
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.horizontalCenterOffset: overlay.shiftX
                    width: pill.width + 2 * pad
                    height: pill.height + 2 * pad

                    Behavior on anchors.topMargin {
                        enabled: !pill.unseen
                        NumberAnimation {
                            duration: Motion.morph
                            easing.type: Motion.easeMorph
                            easing.bezierCurve: Motion.morphCurve
                        }
                    }

                    layer.enabled: swiping
                    layer.effect: MultiEffect {
                        maskEnabled: true
                        maskSource: wall
                    }

                    Item {
                        id: wall
                        width: slot.width
                        height: slot.height
                        visible: false
                        layer.enabled: true

                        Rectangle {
                            id: wallRect
                            anchors.fill: parent
                            readonly property bool sideways: pill.swipeX !== 0
                            readonly property bool leftward: pill.swipeX < 0
                            readonly property real edge: slot.pad / (sideways ? slot.width : slot.height)
                            gradient: Gradient {
                                orientation: wallRect.sideways ? Gradient.Horizontal : Gradient.Vertical
                                GradientStop { position: 0.0; color: wallRect.sideways && !wallRect.leftward ? "white" : "transparent" }
                                GradientStop { position: wallRect.edge; color: "white" }
                                GradientStop { position: 1 - wallRect.edge; color: "white" }
                                GradientStop { position: 1.0; color: wallRect.sideways && wallRect.leftward ? "white" : "transparent" }
                            }
                        }
                    }

                Pill {
                    id: pill
                    anchors.top: parent.top
                    anchors.topMargin: slot.pad
                    anchors.horizontalCenter: parent.horizontalCenter
                    s: overlay.s
                    screenName: overlay.modelData.name
                    monitor: overlay.hyprMon
                    barWindow: overlay
                    surface: overlay.surface
                    onScreen: !overlay.pillHidden
                    unseen: overlay.monFullscreen && opacity === 0
                    onOpacityChanged: if (opacity === 0 && !overlay.levelOver) osdOver = false
                    heldOpen: root.keysMode && root.revealMon === overlay.modelData.name && !overlay.monFullscreen
                    forcePinned: root.peekMon === overlay.modelData.name

                    opacity: overlay.pillHidden ? 0 : pill.swipeFade
                    Behavior on opacity {
                        enabled: !slot.swiping
                        NumberAnimation {
                            duration: Motion.morph
                            easing.type: Motion.easeMorph
                            easing.bezierCurve: Motion.morphCurve
                        }
                    }
                    transform: [
                        Translate { x: pill.swipeX; y: pill.swipeY },
                        Translate {
                            y: overlay.pillHidden ? -(pill.height + overlay.topGap) : 0
                            Behavior on y {
                                NumberAnimation {
                                    duration: Motion.morph
                                    easing.type: Motion.easeMorph
                                    easing.bezierCurve: Motion.morphCurve
                                }
                            }
                        }
                    ]

                    onRequestSurface: (name) => root.toggleSurface(overlay.modelData.name, name)
                    onRequestClose: overlay.dismiss()
                }
                }
            }

            onSurfaceOpenChanged: if (surfaceOpen) focusScope.forceActiveFocus()

            Connections {
                target: pill
                function onQuickChoosingChanged() {
                    if (pill.quickChoosing)
                        focusScope.forceActiveFocus();
                }
                function onClickedOpenChanged() {
                    if (!pill.clickedOpen)
                        return;
                    root.onlyOpen(overlay.modelData.name);
                    focusScope.forceActiveFocus();
                }
            }
            Connections {
                target: pill.current
                function onHoldsFocusChanged() {
                    if (!pill.current.holdsFocus && overlay.surfaceOpen)
                        focusScope.forceActiveFocus();
                }
            }
        }
    }
}
