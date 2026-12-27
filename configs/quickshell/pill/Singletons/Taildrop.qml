pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

/**
 * Files between your own Tailscale machines (Taildrop, which Tailscale still calls alpha). Sending is
 * `tailscale file cp`. Received files wait in a hidden inbox on Linux until something fetches them, so a
 * listener moves them into Downloads as they arrive and says so.
 */
Singleton {
    id: root

    /** Machines that can take a file: { ip, name, online }. */
    property var targets: []
    property bool sending: false
    /** Address and name of the machine a send is running to. */
    property string sendIp: ""
    property string sendName: ""
    property int sendCount: 0
    property string downloads: Quickshell.env("HOME") + "/Downloads"

    signal sent(string name, int count)
    signal failed(string message)

    readonly property bool listening: Flags.tailReceive && Tailscale.up

    function targetOf(ip) {
        return targets.find(t => t.ip === ip) || null;
    }

    function refresh() {
        targetProc.running = true;
    }

    /** "" for a name that isn't valid UTF-8, such as one from an old zip: no program could be told it. */
    function localPath(url) {
        const p = String(url);
        try {
            return p.indexOf("file://") === 0 ? decodeURIComponent(p.substring(7)) : p;
        } catch (e) {
            return "";
        }
    }

    /** One send at a time; an offline machine is refused, because the command would wait for it forever. */
    function send(target, paths) {
        const files = (paths || []).filter(p => p.length > 0 && p[0] === "/");
        if (sending || !target || files.length === 0)
            return;
        if (!target.online) {
            failed(target.name + " is offline");
            return;
        }
        sending = true;
        sendIp = target.ip;
        sendName = target.name;
        sendCount = files.length;
        sendProc.cancelled = false;
        sendProc.command = ["tailscale", "file", "cp", "--update-interval=0"].concat(files, [target.ip + ":"]);
        sendProc.running = true;
    }

    function cancel() {
        sendProc.cancelled = true;
        sendProc.running = false;
    }

    /** Opens a file dialog, then sends what was picked. */
    function pickAndSend(target) {
        if (pickProc.running || sending)
            return;
        pickProc.target = target;
        pickProc.running = true;
    }

    Process {
        id: pickProc
        property var target: null
        command: ["sh", "-c", "if command -v kdialog >/dev/null 2>&1; then kdialog --title 'Send over Tailscale' --multiple --separate-output --getopenfilename \"$HOME\"; "
            + "else zenity --file-selection --multiple --separator='\n' --title='Send over Tailscale'; fi"]
        stdout: StdioCollector {
            onStreamFinished: root.send(pickProc.target, this.text.split("\n"))
        }
    }

    Process {
        id: targetProc
        command: ["tailscale", "file", "cp", "--targets"]
        stdout: StdioCollector {
            onStreamFinished: {
                const now = this.text.split("\n").map(l => l.split("\t")).filter(f => f.length >= 2 && f[0].indexOf(".") > 0)
                    .map(f => ({ ip: f[0].trim(), name: f[1].trim(), online: !(f[2] && f[2].indexOf("offline") >= 0) }));
                if (JSON.stringify(now) !== JSON.stringify(root.targets))
                    root.targets = now;
            }
        }
    }

    Process {
        id: sendProc
        property bool cancelled: false
        stderr: StdioCollector { id: sendErr }
        onExited: (code) => {
            const name = root.sendName;
            root.sending = false;
            root.sendIp = "";
            if (sendProc.cancelled)
                return;
            if (code === 0) {
                root.sent(name, root.sendCount);
            } else {
                const lines = sendErr.text.split(/[\r\n]/).map(l => l.replace(/\x1b\[[0-9;]*[a-zA-Z]/g, "").trim()).filter(l => l.length > 0);
                root.failed(lines.length > 0 ? lines[lines.length - 1] : "The file didn't get through");
            }
        }
    }

    Process {
        running: true
        command: ["xdg-user-dir", "DOWNLOAD"]
        stdout: StdioCollector {
            onStreamFinished: if (this.text.trim().length > 1) root.downloads = this.text.trim()
        }
    }

    /** Paths not announced yet. Several files sent together still land one by one, so they share a notification. */
    property var arrived: []

    function readLine(line) {
        const m = /wrote .+ as (\/.+) \(\d+ bytes\)$/.exec(line);
        if (!m)
            return;
        arrived = arrived.concat([m[1]]);
        settle.restart();
    }

    Timer {
        id: settle
        interval: 1500
        onTriggered: {
            const paths = root.arrived;
            root.arrived = [];
            root.announce(paths);
        }
    }

    /** notify-send waits for the answer, an hour at most, so it runs detached; paths go in as arguments, never into the script. */
    function announce(paths) {
        const first = paths[0].substring(paths[0].lastIndexOf("/") + 1);
        Quickshell.execDetached(["env", "-u", "MALLOC_CONF", "sh", "-c",
            'a=$(timeout 1h notify-send -a Tailscale -i folder-download -A open="$3" -A folder="Show folder" "$1" "$2"); '
            + 'case "$a" in open) xdg-open "$4" ;; folder) xdg-open "$5" ;; esac',
            "sh", paths.length === 1 ? "File received" : paths.length + " files received",
            paths.length === 1 ? first : first + " and " + (paths.length - 1) + " more",
            paths.length === 1 ? "Open" : "Open first", paths[0], downloads]);
    }

    /** pdeathsig: a crashed shell must not leave a second listener behind that takes the files silently. */
    Process {
        id: getProc
        running: root.listening && !retry.running
        command: ["setpriv", "--pdeathsig", "TERM", "tailscale", "file", "get", "--loop", "--verbose", "--conflict=rename", root.downloads]
        stdout: SplitParser { onRead: (line) => root.readLine(line) }
        stderr: SplitParser { onRead: (line) => root.readLine(line) }
        onExited: if (root.listening) retry.restart()
    }

    Timer {
        id: retry
        interval: 30000
    }
}
