pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import "../lib/wallSound.js" as Rules

/**
 * Decides which live wallpapers are heard: the main screen's (WallEngine "soundFrom"), or the next one's while that is silent
 * or muted, and none that is muted by itself. Nothing restarts for it. Scenes: the outputs to keep quiet go into the engine's
 * --sound-hold-file, and it says in --sound-status-dir which ones have something to play. Videos: each mpvpaper has an mpv
 * socket (wallpaper.sh), for the same two things and its volume. With sound off all of them keep quiet: what plays already
 * keeps its sound loaded, so turning it on again takes no restart either. An engine without these options says nothing, so it holds up nobody; nor
 * does a web wallpaper, which always counts as silent: the engine can't tell whether a page has sound.
 */
Singleton {
    id: root

    /** Reading this from the shell creates the singleton, which is lazy otherwise. */
    readonly property bool watching: true
    readonly property string runDir: Quickshell.env("XDG_RUNTIME_DIR") || "/tmp"
    readonly property string holdFile: runDir + "/pillbase-wallpaper-sound-hold"
    readonly property string statusDir: runDir + "/pillbase-wallpaper-sound"

    readonly property var names: Quickshell.screens.map(sc => sc.name).sort()
    readonly property string main: Rules.mainOf(names, WallEngine.soundMain)
    readonly property bool all: WallEngine.soundFrom === "all"
    /** Live wallpapers on connected screens: the map remembers unplugged ones as well. */
    readonly property var live: WallEngine.live.filter(s => names.indexOf(s.output) >= 0)
    /** wallpaper.sh plays one video on every screen with a single mpvpaper */
    readonly property bool oneVideo: live.length === names.length && live.length > 0
        && live.every(s => s.kind === "video" && s.path === live[0].path)

    /** output -> whether its wallpaper has something to play */
    property var sounding: ({})
    property var held: []
    property var waits: ({})
    property var player: ({ player: "", path: "" })

    /** What a wallpaper waits for, "" when it doesn't. */
    function waitText(output) {
        return WallEngine.sound && waits[output] ? "Waiting for " + waits[output] : "";
    }

    function report(output, sounds) {
        if (sounding[output] === sounds)
            return;
        sounding[output] = sounds;
        check.restart();
    }

    onLiveChanged: check.restart()
    onMainChanged: check.restart()
    onAllChanged: check.restart()
    Connections {
        target: WallEngine
        function onConfChanged() { check.restart(); }
    }

    /** Lets a burst settle; the first one also waits until every screen has been asked. */
    Timer {
        id: check
        running: true
        interval: 400
        onTriggered: {
            interval = 60;
            root.apply(false);
        }
    }

    Timer {
        id: gap
        interval: 3000
        onTriggered: root.apply(true)
    }

    function apply(gapOver) {
        const screens = live.map(s => ({ output: s.output, path: s.path, sounds: sounding[s.output] === true && WallEngine.itemVolume(s.path) > 0,
            muted: !WallEngine.sound || WallEngine.mutedOn(s.path, s.output) }));
        const next = Rules.decide(screens, all, main);
        if (!all && !gapOver && Rules.mayBeGap(player, screens, next, main)) {
            if (!gap.running)
                gap.start();
            return;
        }
        gap.stop();
        const who = screens.find(s => s.output === next.player);
        player = { player: next.player, path: who ? who.path : "" };
        held = next.held;
        waits = next.waits;
        const text = held.map(o => o + "\n").join("");
        if (text !== hold.written) {
            hold.written = text;
            hold.setText(text);
        }
    }

    FileView {
        id: hold
        property string written: "-"
        path: root.holdFile
        preload: false
        printErrors: false
        atomicWrites: true
    }

    /** A folder that isn't there yet can't be watched. */
    property bool ready: false
    Process {
        running: true
        command: ["mkdir", "-p", "-m", "700", root.statusDir]
        onExited: root.ready = true
    }

    Variants {
        model: root.ready ? root.live.map(s => s.output) : []

        Scope {
            id: spot
            required property string modelData
            readonly property var wall: root.live.find(s => s.output === modelData) ?? null
            readonly property string path: wall ? wall.path : ""
            readonly property bool video: !!wall && wall.kind === "video"
            readonly property bool scene: !!wall && wall.kind === "scene"

            /** "1", "0", "?" for an engine that is still loading (written by wallpaper.sh), "" for one that never says */
            property string status: ""
            property bool loading: false
            readonly property bool sounds: scene ? status === "1" || (status === "?" && loading)
                : video && (link.audio === 1 || (link.audio < 0 && loading))
            onSoundsChanged: root.report(modelData, sounds)
            Component.onCompleted: root.report(modelData, sounds)
            Component.onDestruction: root.report(modelData, false)

            /** What is about to start counts as heard for a while, or the other screen would play until it says so. */
            function expect() {
                loading = true;
                patience.restart();
            }
            onStatusChanged: if (status === "?") expect()
            Timer {
                id: patience
                interval: 15000
                onTriggered: spot.loading = false
            }

            FileView {
                path: spot.scene ? root.statusDir + "/" + spot.modelData : ""
                watchChanges: true
                printErrors: false
                onLoaded: spot.status = text().trim()
                onLoadFailed: spot.status = ""
                onFileChanged: reload()
            }

            /** The socket of this video's mpvpaper; it goes away and comes back whenever wallpaper.sh starts another one. */
            property bool linked: false
            /** With sound off a new video has no socket, but one that was heard before still does. */
            readonly property bool wanted: video && (WallEngine.sound || linked)
            readonly property string socket: root.runDir + "/pillbase-wallpaper-video-" + (root.oneVideo ? "all" : modelData) + ".sock"
            onWantedChanged: find()
            onSocketChanged: find()
            onPathChanged: if (video) expect()

            function find() {
                link.connected = false;
                linked = false;
                link.audio = -1;
                finder.running = false;
                if (!wanted)
                    return;
                expect();
                finder.running = true;
            }

            Process {
                id: finder
                command: ["sh", "-c", 'i=0; until [ -S "$1" ]; do [ $i -lt 150 ] || exit 1; i=$((i+1)); sleep 0.2; done', "sh", spot.socket]
                onExited: (code) => {
                    if (code !== 0 || !spot.wanted)
                        return;
                    link.path = spot.socket;
                    link.connected = true;
                }
            }

            Timer {
                id: again
                interval: 500
                onTriggered: spot.find()
            }

            Socket {
                id: link
                /** 1 when the video has a sound track, 0 without one, -1 until mpv says */
                property int audio: -1
                function say(command) {
                    write(JSON.stringify({ command: command }) + "\n");
                    flush();
                }
                parser: SplitParser {
                    onRead: line => {
                        let e = {};
                        try {
                            e = JSON.parse(line);
                        } catch (err) {}
                        if (e.event === "property-change" && e.name === "track-list" && Array.isArray(e.data) && e.data.length > 0)
                            link.audio = e.data.some(t => t.type === "audio") ? 1 : 0;
                    }
                }
                onConnectionStateChanged: {
                    spot.linked = connected;
                    if (connected) {
                        say(["observe_property", 1, "track-list"]);
                        spot.sendVolume();
                        spot.sendMute();
                    } else if (spot.wanted) {
                        again.restart();
                    }
                }
                onError: again.restart()
            }

            /** One mpvpaper on every screen is only quiet when none of them is to be heard. */
            readonly property bool quiet: root.oneVideo ? root.live.every(s => root.held.indexOf(s.output) >= 0) : root.held.indexOf(modelData) >= 0
            onQuietChanged: sendMute()
            readonly property int volume: Math.max(0, Math.min(100, WallEngine.itemVolume(path)))
            onVolumeChanged: sendVolume()
            function sendVolume() {
                if (link.connected)
                    link.say(["set_property", "volume", volume]);
            }
            function sendMute() {
                if (link.connected)
                    link.say(["set_property", "mute", quiet]);
            }
        }
    }
}
