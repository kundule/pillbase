pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

/**
 * Tailscale state and exit-node control over the CLI. A light status poll (no peers) keeps the
 * icon honest; the full peer list, around 500 exit nodes, is only parsed at start, when the
 * surface opens and when the current exit is not in the list. Commands run without sudo
 * because the user is the Tailscale operator.
 */
Singleton {
    id: root

    /** BackendState from tailscale (Running, Stopped, NeedsLogin, Starting). Empty until the first read. */
    property string backend: ""
    property string exitIp: ""
    /** Last exit node seen, so a right-click can switch the same one back on. Session only. */
    property string lastExitIp: ""
    property string error: ""
    property bool busy: false
    property bool nodesLoaded: false
    property var nodes: []

    readonly property bool available: backend.length > 0
    readonly property bool up: backend === "Running"
    readonly property bool on: up && exitIp.length > 0
    readonly property var cities: buildCities(nodes, exitIp)
    readonly property var exitNode: findNode(nodes, exitIp)
    readonly property string exitLabel: !on ? "" : (exitNode ? exitNode.city + ", " + exitNode.country : exitIp)
    readonly property string stateText: backend === "Stopped" ? "Disconnected"
        : backend === "NeedsLogin" ? "Needs login"
        : backend === "Starting" ? "Starting"
        : backend

    readonly property var countryNames: ({
        al: "Albania", ar: "Argentina", at: "Austria", au: "Australia", be: "Belgium", bg: "Bulgaria",
        br: "Brazil", ca: "Canada", ch: "Switzerland", cl: "Chile", co: "Colombia", cz: "Czechia",
        de: "Germany", dk: "Denmark", ee: "Estonia", es: "Spain", fi: "Finland", fr: "France",
        gb: "United Kingdom", gr: "Greece", hk: "Hong Kong", hr: "Croatia", hu: "Hungary",
        id: "Indonesia", ie: "Ireland", il: "Israel", it: "Italy", jp: "Japan", mx: "Mexico",
        my: "Malaysia", ng: "Nigeria", nl: "Netherlands", no: "Norway", nz: "New Zealand",
        pe: "Peru", ph: "Philippines", pl: "Poland", pt: "Portugal", ro: "Romania", rs: "Serbia",
        se: "Sweden", sg: "Singapore", si: "Slovenia", sk: "Slovakia", th: "Thailand",
        tr: "Turkey", ua: "Ukraine", us: "United States", za: "South Africa"
    })

    /** Only the city codes I was sure of; anything else shows its code in capitals. */
    readonly property var cityNames: ({
        zrh: "Zurich", lax: "Los Angeles", tor: "Toronto", tyo: "Tokyo", pdx: "Portland",
        tll: "Tallinn", bne: "Brisbane", got: "Gothenburg", mia: "Miami", ams: "Amsterdam",
        den: "Denver", lis: "Lisbon", dal: "Dallas", sjc: "San Jose", beg: "Belgrade",
        par: "Paris", akl: "Auckland", kul: "Kuala Lumpur", mnc: "Manchester", van: "Vancouver",
        osa: "Osaka", mad: "Madrid", mtr: "Montreal", hel: "Helsinki", vie: "Vienna",
        chi: "Chicago", atl: "Atlanta", dus: "Dusseldorf", nyc: "New York", sto: "Stockholm",
        ber: "Berlin", fra: "Frankfurt", osl: "Oslo", bru: "Brussels", buh: "Bucharest",
        slc: "Salt Lake City", phx: "Phoenix", sea: "Seattle", ath: "Athens", lon: "London",
        mil: "Milan", prg: "Prague", bts: "Bratislava", sof: "Sofia", bkk: "Bangkok",
        cph: "Copenhagen", mrs: "Marseille", bog: "Bogota", per: "Perth", syd: "Sydney",
        mel: "Melbourne", adl: "Adelaide", yyc: "Calgary", hkg: "Hong Kong", zag: "Zagreb",
        waw: "Warsaw", bud: "Budapest", mnl: "Manila", ist: "Istanbul", tlv: "Tel Aviv",
        sin: "Singapore", bue: "Buenos Aires", dub: "Dublin", jnb: "Johannesburg", lim: "Lima",
        scl: "Santiago", tia: "Tirana", bcn: "Barcelona", vlc: "Valencia", bos: "Boston",
        hou: "Houston", okc: "Oklahoma City", was: "Washington", lju: "Ljubljana", iev: "Kyiv",
        los: "Lagos", bod: "Bordeaux", pmo: "Palermo", mma: "Malmo", svg: "Stavanger",
        glw: "Glasgow", mkc: "Kansas City", qro: "Queretaro", "for": "Fortaleza", sao: "Sao Paulo"
    })

    function firstV4(ips) {
        if (!ips)
            return "";
        for (var i = 0; i < ips.length; i++)
            if (String(ips[i]).indexOf(".") >= 0)
                return String(ips[i]).split("/")[0];
        return "";
    }

    /** Mullvad-style names (cc-city-wg-NNN) split into country and city; anything else stays under its own hostname. */
    function parseNode(p) {
        var host = p.HostName || "";
        var m = /^([a-z]{2})-([a-z]{3})-wg-(\d+)$/.exec(host);
        if (m) {
            return {
                host: host, ip: firstV4(p.TailscaleIPs), n: parseInt(m[3], 10),
                key: m[1] + "-" + m[2], cc: m[1],
                country: countryNames[m[1]] || m[1].toUpperCase(),
                city: cityNames[m[2]] || m[2].toUpperCase()
            };
        }
        return {
            host: host, ip: firstV4(p.TailscaleIPs), n: 0, key: host, cc: "",
            country: "Your nodes", city: host
        };
    }

    function findNode(list, ip) {
        if (!ip)
            return null;
        for (var i = 0; i < list.length; i++)
            if (list[i].ip === ip)
                return list[i];
        return null;
    }

    /** One entry per city. It picks the lowest-numbered server, or stays on the current one when you are already in that city. */
    function buildCities(list, curIp) {
        var map = {};
        for (var i = 0; i < list.length; i++) {
            var n = list[i];
            var c = map[n.key];
            if (!c) {
                c = { key: n.key, cc: n.cc, country: n.country, city: n.city, ip: n.ip, n: n.n, count: 0, active: false };
                map[n.key] = c;
            }
            c.count++;
            if (n.ip === curIp) {
                c.active = true;
                c.ip = n.ip;
                c.n = n.n;
            } else if (!c.active && n.n < c.n) {
                c.ip = n.ip;
                c.n = n.n;
            }
        }
        var out = Object.keys(map).map(function (k) { return map[k]; });
        out.sort(function (a, b) {
            return a.country.localeCompare(b.country) || a.city.localeCompare(b.city);
        });
        return out;
    }

    function readLight(txt) {
        var j;
        try {
            j = JSON.parse(txt);
        } catch (e) {
            return;
        }
        backend = j.BackendState || "";
        var ip = (j.ExitNodeStatus && j.ExitNodeStatus.TailscaleIPs) ? firstV4(j.ExitNodeStatus.TailscaleIPs) : "";
        exitIp = ip;
        if (ip.length > 0) {
            lastExitIp = ip;
            if (!nodesLoaded && !full.running)
                full.running = true;
        }
    }

    function readFull(txt) {
        var j;
        try {
            j = JSON.parse(txt);
        } catch (e) {
            return;
        }
        var peers = j.Peer || {};
        var out = [];
        for (var k in peers) {
            var p = peers[k];
            if (!p.ExitNodeOption || (!p.Online && !p.ExitNode))
                continue;
            var node = parseNode(p);
            if (node.ip.length > 0)
                out.push(node);
        }
        nodes = out;
        nodesLoaded = true;
    }

    function poll() {
        if (!light.running)
            light.running = true;
    }

    function refreshNodes() {
        if (!full.running)
            full.running = true;
    }

    function run(args) {
        if (cmd.running)
            return;
        error = "";
        busy = true;
        cmd.command = ["tailscale"].concat(args);
        cmd.running = true;
    }

    function setExit(ip) {
        if (ip && ip.length > 0)
            run(["set", "--exit-node=" + ip]);
    }

    function clearExit() {
        run(["set", "--exit-node="]);
    }

    /** True when it handled the toggle; false when there is no previous exit node to switch back on. */
    function toggleExit() {
        if (!up)
            return false;
        if (exitIp.length > 0) {
            clearExit();
            return true;
        }
        if (lastExitIp.length > 0) {
            setExit(lastExitIp);
            return true;
        }
        return false;
    }

    function setUp(want) {
        run([want ? "up" : "down"]);
    }

    /** Counted, not a bool: each open Tailscale view holds one, and the status is read every few seconds only meanwhile. */
    property int watchers: 0
    onWatchersChanged: if (watchers > 0 && installed) poll()

    property bool installed: false

    Process {
        running: true
        command: ["sh", "-c", "command -v tailscale >/dev/null 2>&1"]
        onExited: (code) => {
            root.installed = code === 0;
            if (root.installed) {
                root.poll();
                root.refreshNodes();
            }
        }
    }

    Timer {
        interval: root.watchers > 0 ? 6000 : 30000
        repeat: true
        running: root.installed
        onTriggered: root.poll()
    }

    Process {
        id: light
        command: ["tailscale", "status", "--json", "--peers=false"]
        stdout: StdioCollector {
            id: lightOut
            onStreamFinished: root.readLight(lightOut.text)
        }
    }

    Process {
        id: full
        command: ["tailscale", "status", "--json"]
        stdout: StdioCollector {
            id: fullOut
            onStreamFinished: root.readFull(fullOut.text)
        }
    }

    Process {
        id: cmd
        command: []
        stderr: StdioCollector {
            id: cmdErr
        }
        onExited: (exitCode, exitStatus) => {
            root.busy = false;
            if (exitCode !== 0) {
                var msg = String(cmdErr.text || "").trim().split("\n")[0];
                root.error = msg.length > 0 ? msg : "tailscale exited with code " + exitCode;
            }
            root.poll();
        }
    }
}
