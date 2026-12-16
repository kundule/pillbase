pragma Singleton

import QtQuick
import Quickshell

/**
 * Synced lyrics for the active player. Looks the track up on LRCLIB when it changes,
 * parses the [mm:ss.xx] timestamps, and exposes the line for the current playback position.
 * Only music-style metadata (title, artist and a real length) is looked up.
 */
Singleton {
    id: root

    /** Seconds added to the player position so the line lands slightly early; covers the poll delay. */
    property real offsetSec: 0.25

    /** "none" (nothing to look up), "loading", "synced" or "missing" (no synced lyrics found). */
    property string status: "none"
    property var times: []
    property var texts: []
    property int index: -1

    readonly property bool hasLyrics: status === "synced"
    /** Empty between lines and during instrumental gaps, so the UI should fall back to the title. */
    readonly property string currentLine: (index >= 0 && index < texts.length) ? texts[index] : ""

    readonly property string lookupKey: Players.has
        ? Players.title + "|" + Players.artist + "|" + Math.round(Players.lengthSec) : ""
    onLookupKeyChanged: debounce.restart()

    /** Title and artist can land a moment apart on a track change, so wait before asking. */
    Timer {
        id: debounce
        interval: 400
        onTriggered: root.lookup()
    }

    /** MPRIS position is not pushed, so poll it, the same way Media.qml does. */
    Timer {
        interval: 250
        repeat: true
        running: root.status === "synced" && Players.playing
        onTriggered: root.tick()
    }

    function reset() {
        times = [];
        texts = [];
        index = -1;
        status = "none";
    }

    function get(url, done) {
        var xhr = new XMLHttpRequest();
        xhr.timeout = 8000;
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== XMLHttpRequest.DONE)
                return;
            if (xhr.status !== 200) {
                done(false, null);
                return;
            }
            try {
                done(true, JSON.parse(xhr.responseText));
            } catch (e) {
                done(false, null);
            }
        };
        xhr.open("GET", url);
        xhr.send();
    }

    function lookup() {
        var title = Players.title;
        var artist = Players.artist;
        var len = Math.round(Players.lengthSec);
        var key = lookupKey;
        reset();
        if (!Players.has || title.length === 0 || artist.length === 0 || len <= 0 || Players.live)
            return;
        status = "loading";

        var q = "track_name=" + encodeURIComponent(title) + "&artist_name=" + encodeURIComponent(artist);
        get("https://lrclib.net/api/get?" + q + "&duration=" + len, function (ok, data) {
            if (key !== root.lookupKey)
                return;
            if (ok && data && data.syncedLyrics) {
                root.apply(data.syncedLyrics, title);
                return;
            }
            // Exact match failed (remaster tags, featured artists): fall back to a loose search.
            get("https://lrclib.net/api/search?" + q, function (ok2, list) {
                if (key !== root.lookupKey)
                    return;
                var best = null;
                if (ok2 && list) {
                    for (var i = 0; i < list.length; i++) {
                        if (list[i].syncedLyrics && Math.abs((list[i].duration || 0) - len) <= 3) {
                            best = list[i];
                            break;
                        }
                    }
                }
                if (best) {
                    root.apply(best.syncedLyrics, title);
                } else {
                    root.status = "missing";
                    console.log("Lyrics: no synced lyrics for " + artist + " - " + title);
                }
            });
        });
    }

    function apply(lrc, title) {
        var pairs = parse(lrc);
        if (pairs.length === 0) {
            status = "missing";
            return;
        }
        var t = [];
        var x = [];
        for (var i = 0; i < pairs.length; i++) {
            t.push(pairs[i].t);
            x.push(pairs[i].x);
        }
        times = t;
        texts = x;
        index = -1;
        status = "synced";
        console.log("Lyrics: loaded " + pairs.length + " lines for " + title);
        tick();
    }

    /** Handles repeated timestamps on one line ("[00:10.00][01:30.00] chorus") and 2 or 3 digit fractions. */
    function parse(lrc) {
        var out = [];
        var lines = lrc.split("\n");
        for (var i = 0; i < lines.length; i++) {
            var m = lines[i].match(/^\s*((?:\[\d+:\d+(?:[.:]\d+)?\])+)\s*(.*)$/);
            if (!m)
                continue;
            var text = m[2].trim();
            var re = /\[(\d+):(\d+)(?:[.:](\d+))?\]/g;
            var s;
            while ((s = re.exec(m[1])) !== null) {
                var frac = s[3] ? parseInt(s[3], 10) / Math.pow(10, s[3].length) : 0;
                out.push({ t: parseInt(s[1], 10) * 60 + parseInt(s[2], 10) + frac, x: text });
            }
        }
        out.sort(function (a, b) { return a.t - b.t; });
        return out;
    }

    function tick() {
        var p = Players.active;
        if (!p || times.length === 0 || !p.positionSupported)
            return;
        p.positionChanged();
        var pos = p.position + offsetSec;
        var lo = 0;
        var hi = times.length - 1;
        var idx = -1;
        while (lo <= hi) {
            var mid = (lo + hi) >> 1;
            if (times[mid] <= pos) {
                idx = mid;
                lo = mid + 1;
            } else {
                hi = mid - 1;
            }
        }
        if (idx !== index)
            index = idx;
    }
}
