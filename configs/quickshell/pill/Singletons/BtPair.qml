pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

/**
 * One Bluetooth pairing at a time, for the panel and Settings alike. bt-pair.py does the talking; what the device wants to know
 * lands in `ask` until `answer` or `cancel`.
 */
Singleton {
    id: root

    /** Device being paired, empty when none is. */
    property string address: ""
    property string name: ""
    readonly property bool busy: address.length > 0

    /** "confirm", "pin", "passkey", "authorize" or "show"; empty while nothing is asked. */
    property string ask: ""
    property string code: ""
    property int entered: 0

    /** The last pairing that didn't work out, for a few seconds. */
    property string failedAddress: ""
    property string error: ""

    signal paired(string name, bool connected)
    signal failed(string message)

    /** Views that show a pairing right now. With none, a notification says what they would. */
    property int watchers: 0

    readonly property bool typed: ask === "pin" || ask === "passkey"
    readonly property string question: ask === "confirm" ? "Does it show " + code + "?"
        : ask === "authorize" ? "Let it pair?"
        : ask === "pin" ? "Type its PIN, often 0000"
        : ask === "passkey" ? "Type the code it shows"
        : ask === "show" ? (entered > 0 ? "Type " + code + " on it, " + entered + " of " + code.length : "Type " + code + " on it, then Enter")
        : ""

    function pair(d, label) {
        if (!d || !d.address || proc.running)
            return;
        address = d.address;
        name = label || d.address;
        failedAddress = "";
        error = "";
        proc.outcome = null;
        proc.stdinEnabled = true;
        proc.command = ["python3", Quickshell.env("HOME") + "/.config/hypr/scripts/bt-pair.py", d.address];
        proc.running = true;
    }

    /** True or false, or the typed code. Unusable codes leave the question open. */
    function answer(value) {
        if (ask.length > 0 && ask !== "show")
            proc.write(JSON.stringify({ answer: value }) + "\n");
    }

    /** Closing its input lets the script call the pairing off properly. */
    function cancel() {
        if (!proc.running)
            return;
        proc.stdinEnabled = false;
        stubborn.restart();
    }

    Timer {
        id: stubborn
        interval: 2000
        onTriggered: proc.running = false
    }

    function read(line) {
        let e;
        try {
            e = JSON.parse(line);
        } catch (x) {
            return;
        }
        if (e.ask === undefined) {
            proc.outcome = e;
            return;
        }
        const fresh = e.ask !== ask;
        code = e.code || "";
        entered = e.entered || 0;
        ask = e.ask;
        if (fresh && ask.length > 0)
            tell(name, "Open Bluetooth to finish pairing");
    }

    function tell(title, body) {
        if (watchers <= 0)
            Quickshell.execDetached(["env", "-u", "MALLOC_CONF", "notify-send", "-a", "Bluetooth", "-i", "bluetooth", "--", title, body]);
    }

    Process {
        id: proc
        property var outcome: null
        stdout: SplitParser { onRead: (line) => root.read(line) }
        onExited: {
            stubborn.stop();
            const o = outcome || { error: "Pairing failed" }, addr = root.address, name = root.name;
            const called = !stdinEnabled;
            root.ask = "";
            root.address = "";
            if (o.done) {
                root.paired(name, o.connected);
                root.tell(name, o.connected ? "Paired and connected" : "Paired, but it didn't connect");
            } else if (!called && o.error !== "Cancelled") {
                root.failedAddress = addr;
                root.error = o.error;
                forget.restart();
                root.failed(o.error);
                root.tell(name, o.error);
            }
        }
    }

    Timer {
        id: forget
        interval: 6000
        onTriggered: root.failedAddress = ""
    }
}
