pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import "../lib/monitors.js" as Mon

/**
 * Single owner of screen vibrance (nvibrant) and monitor brightness (ddcutil, brightnessctl), with the persisted vibrance percent as the source of truth.
 */
Singleton {
    id: root

    readonly property string stateFile: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/ricelin/nvibrant-value"

    property int vibrance: 40

    /** "" when vibrance applies, "building" while nvibrant compiles for a new driver, "unavailable" when it cannot be set. */
    property string vibranceState: ""
    property int pendingVibranceRaw: -1
    readonly property string vibranceScript: Quickshell.env("HOME") + "/.config/hypr/scripts/vibrance.sh"

    /**
     * DDC monitors from `ddcutil detect` as `[{ bus, label }]`, labelled by DRM connector or else the I2C bus number.
     */
    property var ddcMonitors: []

    /** Brightness percent per DDC bus, read once after detect and kept by setBrightness. */
    property var ddcPct: ({})
    property bool detected: false

    /** True once an internal backlight has been found under /sys/class/backlight. */
    property bool backlightPresent: false

    /** Current internal-backlight level, 0..100. */
    property int backlightPct: 75

    /**
     * Re-applies the saved vibrance once, and since singletons init lazily a startup caller must reference this for it to fire.
     */
    function restore() {
        var raw = vibState.text();
        var v = parseInt((raw || "40").trim());
        root.vibrance = isNaN(v) ? 40 : v;
        if (raw && raw.trim().length)
            applyVibrance(root.vibrance);
    }

    function setVibrance(pct) {
        root.vibrance = Math.round(pct);
        applyVibrance(pct);
        saveVibrance(pct);
    }

    function applyVibrance(pct) {
        var raw = Math.round(Math.max(0, Math.min(100, pct)) * 1023 / 100);
        if (vibProc.running) {
            root.pendingVibranceRaw = raw;
            return;
        }
        vibProc.command = [root.vibranceScript, String(raw)];
        vibProc.running = true;
    }

    function saveVibrance(pct) {
        Quickshell.execDetached(["sh", "-c",
            'mkdir -p "$(dirname "$1")" && printf "%s\n" "$2" > "$1"',
            "_", root.stateFile, String(Math.round(pct))]);
    }

    function detect() {
        if (detected) {
            hdrScan.running = true;
            return;
        }
        detected = true;
        ddcDetect.running = true;
        blDetect.running = true;
    }

    function storePct(bus, pct) {
        var m = Object.assign({}, ddcPct);
        m[bus] = pct;
        ddcPct = m;
    }

    /** HDR connectors and their live SDR brightness; their panels ignore DDC, so the slider drives Hyprland's SDR brightness there instead. */
    property var hdrOutputs: ({})
    readonly property string monitorsPath: Quickshell.env("HOME") + "/.config/hypr/modules/monitors.lua"

    function labelFor(bus) {
        for (var i = 0; i < ddcMonitors.length; i++)
            if (ddcMonitors[i].bus === bus)
                return ddcMonitors[i].label;
        return "";
    }

    /** A narrow band around Hyprland's neutral 1.0 (at 67%): wider goes murky at the bottom and washes out at the top. */
    function pctToSdr(pct) {
        return Math.round(Math.max(0.5, Math.min(1.25, 0.5 + pct * 0.0075)) * 100) / 100;
    }

    function sdrToPct(sdr) {
        return Math.round(Math.max(5, Math.min(100, (sdr - 0.5) / 0.0075)));
    }

    function setBrightness(bus, pct) {
        storePct(bus, pct);
        hdrBright.out = labelFor(bus);
        hdrBright.bus = bus;
        hdrBright.pct = pct;
        hdrBright.running = false;
        hdrBright.running = true;
    }

    /** Re-evaluates the whole hl.monitor spec (Hyprland resets any field left out) with the new sdrbrightness, then saves that one field. */
    Process {
        id: hdrBright
        property string out: ""
        property string bus: ""
        property int pct: 75
        command: ["hyprctl", "monitors", "-j"]
        stdout: StdioCollector {
            onStreamFinished: {
                var mon = Mon.parse(this.text).find(function (m) { return m.name === hdrBright.out; });
                if (!mon || (mon.cm !== "hdr" && mon.cm !== "hdredid")) {
                    Quickshell.execDetached(["timeout", "3", "ddcutil", "setvcp", "10",
                        String(hdrBright.pct), "--bus", hdrBright.bus, "--noverify"]);
                    return;
                }
                var sdr = root.pctToSdr(hdrBright.pct);
                monLua.reload();
                var text = monLua.text();
                var lua = Mon.readMonitor(text, mon.name);
                var d = Mon.draftFrom(mon, lua);
                d.sdrbrightness = sdr;
                Quickshell.execDetached(["hyprctl", "eval", Mon.fullSpec(mon.name, lua, d) + " return \"ok\""]);
                if (lua) {
                    var r = Mon.setFields(text, mon.name, { sdrbrightness: sdr });
                    if (r.ok)
                        monLua.setText(r.text);
                }
            }
        }
    }

    /** Finds HDR outputs and seeds their slider from the live SDR brightness. */
    Process {
        id: hdrScan
        command: ["hyprctl", "monitors", "-j"]
        stdout: StdioCollector {
            onStreamFinished: {
                var map = {};
                var mons = Mon.parse(this.text);
                for (var i = 0; i < mons.length; i++)
                    if (mons[i].cm === "hdr" || mons[i].cm === "hdredid")
                        map[mons[i].name] = mons[i].sdrBrightness;
                root.hdrOutputs = map;
                for (var j = 0; j < root.ddcMonitors.length; j++) {
                    var b = root.ddcMonitors[j];
                    if (map[b.label] !== undefined)
                        root.storePct(b.bus, root.sdrToPct(map[b.label]));
                }
            }
        }
    }

    FileView {
        id: monLua
        path: root.monitorsPath
        blockLoading: true
        atomicWrites: true
        printErrors: false
    }

    /**
     * Harmless on machines without /sys/class/backlight or brightnessctl, since it just finds no device.
     */
    function setBacklight(pct) {
        root.backlightPct = Math.round(Math.max(1, Math.min(100, pct)));
        Quickshell.execDetached(["brightnessctl", "set", root.backlightPct + "%"]);
    }

    /**
     * Parses a `ddcutil getvcp --brief` line into a brightness percent, or -1 when no value is present.
     */
    function parseBrightness(text) {
        var m = text.match(/C\s+(\d+)\s+/);
        return m ? parseInt(m[1], 10) : -1;
    }

    Process {
        id: vibProc
        running: false
        stdout: SplitParser {
            onRead: (line) => {
                if (line.trim() === "building")
                    root.vibranceState = "building";
            }
        }
        onExited: (code) => {
            root.vibranceState = code === 0 ? "" : "unavailable";
            if (root.pendingVibranceRaw >= 0)
                Qt.callLater(function() {
                    var raw = root.pendingVibranceRaw;
                    root.pendingVibranceRaw = -1;
                    root.applyVibrance(raw * 100 / 1023);
                });
        }
    }

    Process {
        id: ddcDetect
        command: ["ddcutil", "detect", "--brief"]
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                var mons = [];
                var blocks = this.text.split(/\bDisplay \d+/);
                for (var i = 0; i < blocks.length; i++) {
                    var bus = /I2C bus:\s+\/dev\/i2c-(\d+)/.exec(blocks[i]);
                    var conn = /DRM connector:\s+card\d+-(\S+)/.exec(blocks[i]);
                    if (bus)
                        mons.push({ bus: bus[1], label: conn ? conn[1] : "BUS " + bus[1] });
                }
                root.ddcMonitors = mons;
                ddcRead.command = ["sh", "-c", "for b; do printf '%s %s\\n' \"$b\" \"$(timeout 3 ddcutil getvcp 10 --bus \"$b\" --brief)\"; done", "_"]
                    .concat(mons.map(function(d) { return d.bus; }));
                ddcRead.running = mons.length > 0;
            }
        }
    }

    /** One sequential getvcp per bus, so two monitors never fight over the I2C lines. */
    Process {
        id: ddcRead
        onExited: hdrScan.running = true
        stdout: SplitParser {
            onRead: (line) => {
                var v = root.parseBrightness(line);
                if (v >= 0)
                    root.storePct(line.split(" ")[0], v);
            }
        }
    }

    Process {
        id: blDetect
        command: ["sh", "-c", "dev=$(ls /sys/class/backlight 2>/dev/null | head -n1); [ -n \"$dev\" ] || exit 0; max=$(cat /sys/class/backlight/$dev/max_brightness); cur=$(cat /sys/class/backlight/$dev/brightness); echo \"$(( cur * 100 / max ))\""]
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                var v = parseInt(this.text.trim(), 10);
                if (!isNaN(v)) {
                    root.backlightPct = Math.max(1, Math.min(100, v));
                    root.backlightPresent = true;
                }
            }
        }
    }

    FileView {
        id: vibState
        path: root.stateFile
        blockLoading: true
        printErrors: false
    }
}
