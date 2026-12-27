pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Bluetooth
import "../Singletons"
import "app.js" as App

/**
 * Wired, Wi-Fi, Bluetooth and Tailscale in one place. Changes go through nmcli, BtPair and tailscale one at a
 * time. The lists hold plain names and addresses, rebuilt only when they really change, so a rescan never takes the
 * keyboard out of a password being typed.
 */
AppPage {
    id: page
    pageId: "connections"
    resettable: false
    tabs: Tailscale.available ? ["Network", "Bluetooth", "Tailscale"] : ["Network", "Bluetooth"]

    // ── One command at a time ────────────────────────────────────────────────
    property bool busy: false
    /** Name or address the running command is about, for its row's status line. */
    property string busyOn: ""

    /** `okMsg` toasts on success, the tool's own last line otherwise; `opts` takes `input` for stdin and `failed` to clean up. */
    function run(target, argv, okMsg, opts) {
        if (busy)
            return;
        busy = true;
        busyOn = target;
        job.okMsg = okMsg;
        job.input = opts && opts.input ? opts.input : "";
        job.failed = opts && opts.failed ? opts.failed : null;
        job.command = argv;
        job.running = true;
    }

    Process {
        id: job
        property string okMsg: ""
        property string input: ""
        property var failed: null
        stdinEnabled: true
        stdout: StdioCollector { id: jobOut }
        stderr: StdioCollector { id: jobErr }
        onStarted: {
            if (input.length > 0)
                write(input + "\n");
            input = "";
        }
        onExited: (code) => {
            const failed = job.failed;
            job.failed = null;
            page.busy = false;
            page.busyOn = "";
            if (code === 0) {
                if (job.okMsg.length > 0)
                    App.toast(job.okMsg);
            } else {
                const lines = (jobErr.text + "\n" + jobOut.text).split("\n").map(l => l.trim()).filter(l => l.length > 0);
                const err = lines.find(l => l.indexOf("Error") === 0 || l.indexOf("Failed") === 0) || lines[0] || "";
                App.toast(err.length > 0 ? err.replace(/^Error:\s*/, "") : "That didn't work", "error");
                if (failed)
                    failed();
            }
            page.refreshNet();
        }
    }

    Process {
        id: copyProc
    }
    function copy(text, what) {
        copyProc.command = ["wl-copy", "--", text];
        copyProc.running = true;
        App.toast(what + " copied");
    }

    // ── Network state from nmcli ─────────────────────────────────────────────
    property var devices: []
    property var profiles: []
    property var security: ({})
    readonly property var wired: devices.filter(d => d.type === "ethernet")
    readonly property var wifiInfo: devices.find(d => d.type === "wifi") || null
    readonly property var wifiSaved: profiles.filter(p => p.type === "802-11-wireless" && p.name !== "PillbaseHotspot" && p.name !== "RicelinHotspot")

    /** Fields of one `nmcli -t` line, with its escaped colons and backslashes put back. */
    function fields(line) {
        const out = [""];
        for (let i = 0; i < line.length; i++) {
            if (line[i] === "\\" && i + 1 < line.length)
                out[out.length - 1] += line[++i];
            else if (line[i] === ":")
                out.push("");
            else
                out[out.length - 1] += line[i];
        }
        return out;
    }

    function parseDevices(text) {
        const out = [];
        let d = null;
        for (const line of text.split("\n")) {
            const at = line.indexOf(":");
            if (at < 0)
                continue;
            const k = line.slice(0, at);
            const v = line.slice(at + 1).replace(/\\(.)/g, "$1");
            if (k === "GENERAL.DEVICE") {
                d = { name: v, type: "", state: 0, mac: "", con: "", speed: "", ip: "", gateway: "", dns: [] };
                out.push(d);
            } else if (!d) {
                continue;
            } else if (k === "GENERAL.TYPE") {
                d.type = v;
            } else if (k === "GENERAL.STATE") {
                d.state = parseInt(v, 10) || 0;
            } else if (k === "GENERAL.HWADDR") {
                d.mac = v;
            } else if (k === "GENERAL.CONNECTION") {
                d.con = v;
            } else if (k === "CAPABILITIES.SPEED") {
                d.speed = v === "unknown" ? "" : v;
            } else if (k === "IP4.GATEWAY") {
                d.gateway = v;
            } else if (k.indexOf("IP4.ADDRESS") === 0 && d.ip.length === 0) {
                d.ip = v.split("/")[0];
            } else if (k.indexOf("IP4.DNS") === 0) {
                d.dns.push(v);
            }
        }
        return out;
    }

    /** Swaps a list in only when it changed, so its rows are not rebuilt for nothing. */
    function keep(old, now) {
        return JSON.stringify(old) === JSON.stringify(now) ? old : now;
    }

    function refreshNet() {
        devProc.running = true;
        profProc.running = true;
        secProc.running = true;
    }

    Process {
        id: devProc
        command: ["nmcli", "-t", "-f", "GENERAL.DEVICE,GENERAL.TYPE,GENERAL.STATE,GENERAL.HWADDR,GENERAL.CONNECTION,CAPABILITIES.SPEED,IP4.ADDRESS,IP4.GATEWAY,IP4.DNS", "device", "show"]
        stdout: StdioCollector {
            onStreamFinished: page.devices = page.keep(page.devices, page.parseDevices(this.text))
        }
    }

    Process {
        id: profProc
        command: ["nmcli", "-t", "-f", "NAME,UUID,TYPE,AUTOCONNECT", "connection", "show"]
        stdout: StdioCollector {
            onStreamFinished: page.profiles = page.keep(page.profiles, this.text.split("\n").map(l => page.fields(l)).filter(f => f.length === 4)
                .map(f => ({ name: f[0], uuid: f[1], type: f[2], auto: f[3] === "yes" })).sort((a, b) => a.name.localeCompare(b.name)))
        }
    }

    Process {
        id: secProc
        command: ["nmcli", "-t", "-f", "SSID,SECURITY", "device", "wifi", "list", "--rescan", "no"]
        stdout: StdioCollector {
            onStreamFinished: {
                const map = {};
                for (const line of this.text.split("\n")) {
                    const f = page.fields(line);
                    if (f.length === 2 && f[0].length > 0)
                        map[f[0]] = f[1];
                }
                page.security = page.keep(page.security, map);
            }
        }
    }

    Component.onCompleted: {
        countBt();
        refreshNet();
        syncWifi();
        syncBt();
        prefsProc.running = Tailscale.available;
        Tailscale.watchers++;
    }

    Timer {
        interval: 5000
        repeat: true
        running: page.currentTab === "Network" && !page.busy
        onTriggered: page.refreshNet()
    }

    // ── Wi-Fi ────────────────────────────────────────────────────────────────
    /** SSIDs in range: the connected one, then saved, then by bars. */
    property var ssids: []
    /** Network whose password field is open, and what was typed in it. */
    property string askSsid: ""
    property string pwDraft: ""
    property bool pwShown: false
    property string confirmForget: ""

    function netOf(ssid) {
        return Net.wifiNets.find(n => n && n.name === ssid) || null;
    }
    function savedOf(ssid) {
        return wifiSaved.find(p => p.name === ssid) || null;
    }
    function secured(ssid) {
        const v = security[ssid];
        // not listed yet: ask, an open network then only costs one needless field
        return v === undefined || (v !== "" && v !== "--");
    }
    function bars(n) {
        const v = n ? n.signalStrength || 0 : 0;
        return v > 0.66 ? 3 : v > 0.33 ? 2 : 1;
    }

    function syncWifi() {
        const rank = n => n.connected ? 0 : savedOf(n.name) ? 1 : 2;
        const seen = {};
        const list = Net.wifiNets.filter(n => n && n.name && !seen[n.name] && (seen[n.name] = true));
        list.sort((a, b) => rank(a) - rank(b) || bars(b) - bars(a) || a.name.localeCompare(b.name));
        if (askSsid.length === 0)
            ssids = keep(ssids, list.map(n => n.name));
    }

    readonly property string wifiKey: Net.wifiOn + "|" + Net.wifiNets.map(n => n ? n.name + (n.connected ? "*" : "") + bars(n) : "").join("|")
    onWifiKeyChanged: Qt.callLater(syncWifi)
    onWifiSavedChanged: Qt.callLater(syncWifi)
    onAskSsidChanged: {
        pwDraft = "";
        pwShown = false;
        if (askSsid.length === 0) {
            activeForm = null;
            Qt.callLater(syncWifi);
        }
    }

    function cancel(outside) {
        if (askSsid.length === 0)
            return false;
        askSsid = "";
        return true;
    }

    function joinWifi(ssid) {
        const p = savedOf(ssid);
        if (p) {
            run(ssid, ["nmcli", "connection", "up", "uuid", p.uuid], "Connected to " + ssid);
        } else if (secured(ssid)) {
            askSsid = ssid;
        } else {
            run(ssid, ["nmcli", "device", "wifi", "connect", ssid], "Connected to " + ssid, { failed: () => dropProfile(ssid) });
        }
    }

    /** The password goes in through stdin: a command line is readable by every user while it runs. */
    function joinWithPassword(ssid, pw) {
        if (pw.length === 0 || busy)
            return;
        run(ssid, ["nmcli", "--ask", "device", "wifi", "connect", ssid], "Connected to " + ssid,
            { input: pw, failed: () => dropProfile(ssid) });
        askSsid = "";
    }

    /** A failed first connect leaves a profile that would look saved and never work. */
    function dropProfile(ssid) {
        dropProc.command = ["nmcli", "connection", "delete", "id", ssid];
        dropProc.running = true;
    }
    Process {
        id: dropProc
        onExited: page.refreshNet()
    }

    function forgetWifi(p) {
        if (confirmForget !== p.uuid) {
            confirmForget = p.uuid;
            forgetTimer.restart();
            return;
        }
        confirmForget = "";
        run(p.name, ["nmcli", "connection", "delete", "uuid", p.uuid], p.name + " forgotten");
    }
    Timer {
        id: forgetTimer
        interval: 4000
        onTriggered: {
            page.confirmForget = "";
            page.confirmBt = "";
        }
    }

    Binding {
        target: Net.wifiDev
        property: "scannerEnabled"
        value: true
        when: Net.wifiDev !== null && Net.wifiOn && page.currentTab === "Network"
    }

    // ── Bluetooth ────────────────────────────────────────────────────────────
    property var btKnown: []
    property var btNew: []
    property string confirmBt: ""
    readonly property bool btScanning: Net.btAdapter ? Net.btAdapter.discovering === true : false

    function btOf(addr) {
        return Bluetooth.devices.values.find(d => d && d.address === addr) || null;
    }
    /** Empty when BlueZ only echoes the address back as a name. */
    function btName(d) {
        const n = d ? String(d.deviceName || d.name || "") : "";
        return n.replace(/[-_]/g, ":").toUpperCase() === String(d ? d.address : "").toUpperCase() ? "" : n;
    }

    /** A device is linked before its pairing is through, but its question is among the new ones. */
    function syncBt() {
        const all = Bluetooth.devices.values.filter(d => d && d.address);
        const byName = (a, b) => btName(a).localeCompare(btName(b)) || a.address.localeCompare(b.address);
        btKnown = keep(btKnown, all.filter(d => (d.paired || d.connected) && d.address !== BtPair.address).sort((a, b) => (b.connected ? 1 : 0) - (a.connected ? 1 : 0) || byName(a, b)).map(d => d.address));
        btNew = keep(btNew, all.filter(d => d.address === BtPair.address || (!d.paired && !d.connected && btName(d).length > 0)).sort(byName).map(d => d.address));
    }

    readonly property string btKey: Bluetooth.devices.values.map(d => d ? d.address + d.paired + d.connected + btName(d) : "").join("|") + BtPair.address
    onBtKeyChanged: Qt.callLater(syncBt)

    /** Stops by itself: scanning costs battery and slows connected devices down. */
    function btScan(on) {
        if (!Net.btAdapter)
            return;
        Net.btAdapter.discovering = on;
        startedScan = on;
        if (on)
            scanTimer.restart();
        else
            scanTimer.stop();
    }
    property bool startedScan: false
    Timer {
        id: scanTimer
        interval: 30000
        onTriggered: page.btScan(false)
    }
    onCurrentTabChanged: if (startedScan && currentTab !== "Bluetooth") btScan(false)
    Component.onDestruction: {
        Tailscale.watchers--;
        btWatched = false;
        if (startedScan && Net.btAdapter)
            Net.btAdapter.discovering = false;
    }

    /** Counted by hand: the page may go while its tab is up. */
    property bool btWatched: currentTab === "Bluetooth"
    property bool btCounted: false
    onBtWatchedChanged: countBt()
    function countBt() {
        if (btWatched === btCounted)
            return;
        btCounted = btWatched;
        BtPair.watchers += btWatched ? 1 : -1;
    }

    Connections {
        target: BtPair
        enabled: page.btWatched
        function onPaired(name, connected) { App.toast(connected ? name + " paired" : name + " paired, but it didn't connect"); }
        function onFailed(message) { App.toast(message, "error"); }
    }

    function btForget(d) {
        if (confirmBt !== d.address) {
            confirmBt = d.address;
            forgetTimer.restart();
            return;
        }
        confirmBt = "";
        d.forget();
    }

    function btSub(d) {
        if (!d)
            return "";
        if (BtPair.address === d.address)
            return BtPair.question || "Pairing…";
        if (d.state === BluetoothDeviceState.Connecting)
            return "Connecting…";
        const parts = [d.connected ? "Connected" : d.paired ? "Paired" : "Not paired"];
        const up = Peripherals.byMac[String(d.address).toUpperCase()];
        if (d.connected && up)
            parts.push(Peripherals.pct(up) + "% battery");
        else if (d.connected && d.batteryAvailable)
            parts.push(Math.round(d.battery * 100) + "% battery");
        return parts.join(" · ");
    }

    // ── Tailscale ────────────────────────────────────────────────────────────
    property var tsPrefs: ({})
    property var tsSelf: null
    property var tsPeers: []

    Process {
        id: prefsProc
        command: ["tailscale", "get", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    page.tsPrefs = JSON.parse(this.text);
                } catch (e) {}
            }
        }
    }

    /** Your own machines; Mullvad's hundreds of exit nodes stay in the exit node list. */
    Process {
        id: peersProc
        command: ["tailscale", "status", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                let j = null;
                try {
                    j = JSON.parse(this.text);
                } catch (e) {
                    return;
                }
                const row = p => ({ name: String(p.DNSName || p.HostName || "").split(".")[0], ip: Tailscale.firstV4(p.TailscaleIPs), os: p.OS || "", online: p.Online === true });
                page.tsSelf = j.Self ? row(j.Self) : null;
                const peers = Object.values(j.Peer || {}).filter(p => !/^[a-z]{2}-[a-z]{3}-/.test(p.HostName || "") && p.OS);
                page.tsPeers = page.keep(page.tsPeers, peers.map(row).sort((a, b) => (b.online ? 1 : 0) - (a.online ? 1 : 0) || a.name.localeCompare(b.name)));
            }
        }
    }

    Timer {
        interval: 10000
        repeat: true
        triggeredOnStart: true
        running: page.currentTab === "Tailscale"
        onTriggered: {
            peersProc.running = true;
            prefsProc.running = true;
            Taildrop.refresh();
        }
    }

    Connections {
        target: Tailscale
        function onBusyChanged() {
            if (!Tailscale.busy) {
                prefsProc.running = true;
                peersProc.running = true;
            }
        }
        function onErrorChanged() {
            if (Tailscale.error.length > 0)
                App.toast(Tailscale.error, "error");
        }
    }

    Connections {
        target: Taildrop
        function onSent(name, count) {
            App.toast((count === 1 ? "File" : count + " files") + " sent to " + name);
        }
        function onFailed(message) {
            App.toast(message, "error");
        }
    }

    component PrefRow: AppRow {
        id: pr
        property string pref: ""
        readonly property bool on: page.tsPrefs[pref] === true
        clickable: Tailscale.up && !Tailscale.busy
        onClicked: Tailscale.run(["set", "--" + pr.pref + "=" + !pr.on])
        AppToggle {
            enabled: pr.clickable
            checked: pr.on
            onToggled: (on) => Tailscale.run(["set", "--" + pr.pref + "=" + on])
        }
    }

    // ── Network tab ──────────────────────────────────────────────────────────
    AppGroup {
        tab: "Network"
        title: "Wired"
        visible: page.currentTab === tab && page.wired.length > 0

        Repeater {
            model: page.wired.map(d => d.name)

            AppRow {
                id: wr
                required property string modelData
                readonly property var dev: page.wired.find(d => d.name === modelData) || null
                readonly property bool up: dev !== null && dev.state === 100
                readonly property bool plugged: dev !== null && dev.state >= 30
                label: up ? dev.con : "Ethernet"
                sub: !dev ? "" : page.busyOn === modelData ? "Working…" : up ? [modelData, dev.speed].filter(v => v.length > 0).join(" · ")
                    : plugged ? modelData + " · Disconnected" : modelData + " · No cable"
                key: "conn.wired"
                AppToggle {
                    enabled: wr.plugged && !page.busy
                    opacity: enabled ? 1 : 0.4
                    checked: wr.up
                    onToggled: (on) => page.run(wr.modelData, ["nmcli", "device", on ? "connect" : "disconnect", wr.modelData], on ? "Connected" : "Disconnected")
                }
            }
        }
    }

    AppGroup {
        tab: "Network"
        title: "Wi-Fi"
        visible: page.currentTab === tab && Net.wifiDev !== null

        AppRow {
            label: "Wi-Fi"
            sub: !Net.wifiOn ? "Off" : Net.wifiActive ? "Connected to " + Net.wifiActive.name : "Not connected"
            key: "conn.wifi"
            clickable: true
            onClicked: Net.toggleWifi()
            AppToggle {
                checked: Net.wifiOn
                onToggled: Net.toggleWifi()
            }
        }
    }

    AppGroup {
        tab: "Network"
        title: "Networks in range"
        visible: page.currentTab === tab && Net.wifiDev !== null && Net.wifiOn

        AppRow {
            visible: page.ssids.length === 0
            label: "Looking for networks"
            key: "conn.networks"
        }

        Repeater {
            model: page.ssids

            AppRow {
                id: nr
                required property string modelData
                readonly property var net: page.netOf(modelData)
                readonly property bool on: net !== null && net.connected
                readonly property bool asking: page.askSsid === modelData
                label: modelData
                sub: page.busyOn === modelData ? "Working…"
                    : [on ? "Connected" : page.savedOf(modelData) ? "Saved" : page.secured(modelData) ? "Password needed" : "Open, not encrypted",
                       ["", "Weak signal", "Fair signal", "Strong signal"][page.bars(net)]].join(" · ")

                Row {
                    spacing: 8 * page.s

                    AppField {
                        id: pw
                        visible: nr.asking
                        fieldWidth: 200
                        placeholder: "Password"
                        maxLength: 63
                        input.echoMode: page.pwShown ? TextInput.Normal : TextInput.Password
                        input.onAccepted: page.joinWithPassword(nr.modelData, pw.text)
                        onEdited: (text) => page.pwDraft = text
                        onVisibleChanged: {
                            if (visible) {
                                pw.text = "";
                                page.activeForm = nr;
                                input.forceActiveFocus();
                            }
                        }
                    }
                    AppButton {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: nr.asking
                        kind: "ghost"
                        small: true
                        text: page.pwShown ? "Hide" : "Show"
                        onClicked: page.pwShown = !page.pwShown
                    }
                    AppButton {
                        anchors.verticalCenter: parent.verticalCenter
                        small: true
                        enabled: !page.busy && (!nr.asking || page.pwDraft.length >= 8)
                        kind: nr.asking ? "primary" : "secondary"
                        text: nr.on ? "Disconnect" : "Connect"
                        onClicked: {
                            if (nr.on)
                                page.run(nr.modelData, ["nmcli", "device", "disconnect", Net.wifiDev.name], "Disconnected");
                            else if (nr.asking)
                                page.joinWithPassword(nr.modelData, pw.text);
                            else
                                page.joinWifi(nr.modelData);
                        }
                    }
                }
            }
        }
    }

    AppGroup {
        tab: "Network"
        title: "Saved Wi-Fi networks"
        hint: "The switch joins a network by itself when it's in range"
        visible: page.currentTab === tab && page.wifiSaved.length > 0

        Repeater {
            model: page.wifiSaved

            AppRow {
                id: sr
                required property var modelData
                label: modelData.name
                sub: modelData.auto ? "Joins by itself" : "Only when you pick it"
                key: "conn.saved"

                Row {
                    spacing: 12 * page.s

                    AppButton {
                        anchors.verticalCenter: parent.verticalCenter
                        small: true
                        enabled: !page.busy
                        kind: page.confirmForget === sr.modelData.uuid ? "danger" : "ghost"
                        text: page.confirmForget === sr.modelData.uuid ? "Really forget?" : "Forget"
                        onClicked: page.forgetWifi(sr.modelData)
                    }
                    AppToggle {
                        anchors.verticalCenter: parent.verticalCenter
                        enabled: !page.busy
                        checked: sr.modelData.auto
                        onToggled: (on) => page.run(sr.modelData.name, ["nmcli", "connection", "modify", "uuid", sr.modelData.uuid, "connection.autoconnect", on ? "yes" : "no"], "")
                    }
                }
            }
        }
    }

    AppGroup {
        id: details
        tab: "Network"
        title: "Details"
        hint: "Click a line to copy it"
        readonly property var dev: page.wired.find(d => d.state === 100) || (page.wifiInfo && page.wifiInfo.state === 100 ? page.wifiInfo : null)
        visible: page.currentTab === tab && dev !== null

        Repeater {
            model: !details.dev ? [] : [
                { label: "IP address", value: details.dev.ip },
                { label: "Router", value: details.dev.gateway },
                { label: "DNS", value: details.dev.dns.join(", ") },
                { label: "Hardware address", value: details.dev.mac }
            ].filter(r => r.value.length > 0)

            CopyRow {}
        }
    }

    component CopyRow: AppRow {
        id: cr
        required property var modelData
        label: modelData.label
        key: "conn.details"
        clickable: true
        onClicked: page.copy(modelData.value, modelData.label)
        Text {
            text: cr.modelData.value
            textFormat: Text.PlainText
            color: Theme.subtle
            font.family: Theme.font
            font.pixelSize: 12.5 * page.s
            font.features: { "tnum": 1 }
        }
    }

    // ── Bluetooth tab ────────────────────────────────────────────────────────
    AppGroup {
        tab: "Bluetooth"

        AppRow {
            visible: Net.btAdapter === null
            label: "No Bluetooth adapter"
            sub: "Nothing found on this computer"
        }
        AppRow {
            visible: Net.btAdapter !== null
            label: "Bluetooth"
            sub: Net.btOn ? "On" : "Off"
            key: "conn.bt"
            clickable: true
            onClicked: Net.toggleBt()
            AppToggle {
                checked: Net.btOn
                onToggled: Net.toggleBt()
            }
        }
        AppRow {
            id: discRow
            readonly property bool on: Net.btAdapter !== null && Net.btAdapter.discoverable === true
            function flip() {
                // a phone that finds this computer still has to be allowed to pair with it
                Net.btAdapter.pairable = !on;
                Net.btAdapter.discoverable = !on;
            }
            visible: Net.btOn
            label: "Visible to other devices"
            sub: "Lets a phone or another computer find this one"
            key: "conn.bt.visible"
            clickable: true
            onClicked: flip()
            AppToggle {
                checked: discRow.on
                onToggled: discRow.flip()
            }
        }
    }

    AppGroup {
        tab: "Bluetooth"
        title: "Your devices"
        hint: "The switch lets a device connect by itself"
        visible: page.currentTab === tab && Net.btOn && page.btKnown.length > 0

        Repeater {
            model: page.btKnown

            AppRow {
                id: kr
                required property string modelData
                readonly property var dev: page.btOf(modelData)
                readonly property bool on: dev !== null && dev.connected
                label: page.btName(dev) || modelData
                sub: page.btSub(dev)
                key: "conn.bt.devices"

                Row {
                    spacing: 8 * page.s

                    AppButton {
                        anchors.verticalCenter: parent.verticalCenter
                        small: true
                        kind: page.confirmBt === kr.modelData ? "danger" : "ghost"
                        text: page.confirmBt === kr.modelData ? "Really forget?" : "Forget"
                        onClicked: if (kr.dev) page.btForget(kr.dev)
                    }
                    AppButton {
                        anchors.verticalCenter: parent.verticalCenter
                        small: true
                        text: kr.on ? "Disconnect" : "Connect"
                        onClicked: {
                            if (!kr.dev)
                                return;
                            if (kr.on)
                                kr.dev.disconnect();
                            else
                                kr.dev.connect();
                        }
                    }
                    AppToggle {
                        anchors.verticalCenter: parent.verticalCenter
                        checked: kr.dev !== null && kr.dev.trusted === true
                        onToggled: (on) => { if (kr.dev) kr.dev.trusted = on; }
                    }
                }
            }
        }
    }

    AppGroup {
        tab: "Bluetooth"
        title: "Add a device"
        visible: page.currentTab === tab && Net.btOn

        AppRow {
            label: page.btScanning ? "Looking for devices" : "Find devices"
            sub: "Put the device in pairing mode first"
            key: "conn.bt.scan"
            AppButton {
                text: page.btScanning ? "Stop" : "Scan"
                onClicked: page.btScan(!page.btScanning)
            }
        }

        Repeater {
            model: page.btNew

            AppRow {
                id: br
                required property string modelData
                readonly property var dev: page.btOf(modelData)
                label: page.btName(dev)
                sub: page.btSub(dev)
                readonly property bool pairing: BtPair.address === modelData
                readonly property bool yesNo: pairing && (BtPair.ask === "confirm" || BtPair.ask === "authorize")

                Row {
                    spacing: 8 * page.s

                    Loader {
                        id: code
                        anchors.verticalCenter: parent.verticalCenter
                        active: br.pairing && BtPair.typed
                        visible: active
                        sourceComponent: AppField {
                            fieldWidth: 90
                            maxLength: BtPair.ask === "passkey" ? 6 : 16
                            id: codeField
                            Component.onCompleted: input.forceActiveFocus()
                            /** Its own `accepted` also comes when the focus leaves. */
                            Connections {
                                target: codeField.input
                                function onAccepted() { if (codeField.text.length > 0) BtPair.answer(codeField.text); }
                            }
                        }
                    }
                    AppButton {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: br.yesNo || code.active || !br.pairing
                        enabled: code.item ? code.item.text.length > 0 : br.pairing || !BtPair.busy
                        small: true
                        kind: br.pairing ? "primary" : "secondary"
                        text: br.yesNo ? "Yes" : "Pair"
                        onClicked: br.yesNo ? BtPair.answer(true) : code.item ? BtPair.answer(code.item.text) : BtPair.pair(br.dev, page.btName(br.dev))
                    }
                    /** Last, where Pair was: a second click on that must not be a yes. */
                    AppButton {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: br.pairing
                        small: true
                        kind: "ghost"
                        text: br.yesNo ? "No" : "Cancel"
                        onClicked: br.yesNo ? BtPair.answer(false) : BtPair.cancel()
                    }
                }
            }
        }
    }

    // ── Tailscale tab ────────────────────────────────────────────────────────
    AppGroup {
        tab: "Tailscale"

        AppRow {
            label: "Tailscale"
            sub: Tailscale.up ? "Connected" : Tailscale.backend === "NeedsLogin" ? "Run \"tailscale up\" in a terminal to sign in" : Tailscale.stateText
            key: "conn.ts"
            clickable: !Tailscale.busy && Tailscale.backend !== "NeedsLogin"
            onClicked: Tailscale.setUp(!Tailscale.up)
            AppToggle {
                enabled: !Tailscale.busy && Tailscale.backend !== "NeedsLogin"
                checked: Tailscale.up
                onToggled: (on) => Tailscale.setUp(on)
            }
        }
        AppRow {
            visible: Tailscale.up && page.tsSelf !== null
            label: "This computer"
            sub: page.tsSelf ? page.tsSelf.name + " · click to copy the address" : ""
            clickable: true
            onClicked: page.copy(page.tsSelf.ip, "Address")
            Text {
                text: page.tsSelf ? page.tsSelf.ip : ""
                color: Theme.subtle
                font.family: Theme.font
                font.pixelSize: 12.5 * page.s
            }
        }
    }

    AppGroup {
        tab: "Tailscale"
        title: "Send files"
        hint: "Pick files, or drop them on a machine"
        visible: page.currentTab === tab && Tailscale.up

        AppRow {
            visible: Taildrop.targets.length === 0
            label: "No machines to send to"
            sub: "Sign in to Tailscale on another device with the same account"
            key: "conn.ts.send"
        }

        Repeater {
            model: Taildrop.targets.slice().sort((a, b) => (b.online ? 1 : 0) - (a.online ? 1 : 0) || a.name.localeCompare(b.name))

            AppRow {
                id: dr
                required property var modelData
                readonly property bool mine: Taildrop.sending && Taildrop.sendIp === modelData.ip
                label: modelData.name
                sub: mine ? "Sending " + (Taildrop.sendCount === 1 ? "1 file" : Taildrop.sendCount + " files") + "…"
                    : drop.containsDrag ? "Drop to send" : modelData.online ? "Online" : "Offline"
                key: "conn.ts.send"
                AppButton {
                    small: true
                    enabled: dr.mine || (dr.modelData.online && !Taildrop.sending)
                    kind: dr.mine ? "ghost" : drop.containsDrag ? "primary" : "secondary"
                    text: dr.mine ? "Cancel" : "Send files"
                    onClicked: dr.mine ? Taildrop.cancel() : Taildrop.pickAndSend(dr.modelData)
                }

                DropArea {
                    id: drop
                    parent: dr
                    anchors.fill: parent
                    enabled: dr.modelData.online && !Taildrop.sending
                    keys: ["text/uri-list"]
                    onDropped: (d) => {
                        d.acceptProposedAction();
                        Taildrop.send(dr.modelData, d.urls.map(u => Taildrop.localPath(u)));
                    }
                }
            }
        }

        AppRow {
            label: "Receive files"
            sub: "Files sent to this computer land in " + Taildrop.downloads.replace(Quickshell.env("HOME"), "~")
            key: "conn.ts.receive"
            clickable: true
            onClicked: Flags.tailReceive = !Flags.tailReceive
            AppToggle {
                checked: Flags.tailReceive
                onToggled: (on) => Flags.tailReceive = on
            }
        }
    }

    AppGroup {
        tab: "Tailscale"
        title: "Exit node"
        visible: page.currentTab === tab && Tailscale.up

        AppRow {
            label: "Send all traffic through"
            sub: Tailscale.on ? "Websites see this location" : "Traffic goes out directly"
            key: "conn.ts.exit"
            AppSelect {
                enabled: !Tailscale.busy
                minWidth: 220
                options: [{ label: "No exit node", value: "" }].concat(Tailscale.cities.map(c => ({ label: c.country + ", " + c.city, value: c.ip })))
                value: Tailscale.exitIp
                onPicked: (v) => v.length > 0 ? Tailscale.setExit(v) : Tailscale.clearExit()
            }
        }
        PrefRow {
            label: "Keep the home network reachable"
            sub: "Printers and other local devices still work while an exit node is on"
            key: "conn.ts.lan"
            pref: "exit-node-allow-lan-access"
        }
    }

    AppGroup {
        tab: "Tailscale"
        title: "Options"
        visible: page.currentTab === tab && Tailscale.up

        PrefRow {
            label: "Use Tailscale DNS"
            sub: "Reach your machines by name"
            key: "conn.ts.dns"
            pref: "accept-dns"
        }
        PrefRow {
            label: "Use shared networks"
            sub: "Reach networks your other machines share"
            key: "conn.ts.routes"
            pref: "accept-routes"
        }
        PrefRow {
            label: "Block incoming connections"
            sub: "This computer can reach others, but they can't reach it"
            key: "conn.ts.shields"
            pref: "shields-up"
        }
    }

    AppGroup {
        tab: "Tailscale"
        title: "Your machines"
        hint: "Click one to copy its address"
        visible: page.currentTab === tab && Tailscale.up && page.tsPeers.length > 0

        Repeater {
            model: page.tsPeers

            AppRow {
                id: tr
                required property var modelData
                label: modelData.name
                sub: (modelData.online ? "Online" : "Offline") + (modelData.os.length > 0 ? " · " + modelData.os : "")
                key: "conn.ts.machines"
                clickable: true
                onClicked: page.copy(modelData.ip, "Address")
                Text {
                    text: tr.modelData.ip
                    color: tr.modelData.online ? Theme.subtle : Theme.textFaint
                    font.family: Theme.font
                    font.pixelSize: 12.5 * page.s
                }
            }
        }
    }
}
