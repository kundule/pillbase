pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

/**
 * Pictures that other programs name: notification icons, covers, tray icons. Opening a named pipe waits for a writer and would
 * freeze the pill for good, so a path only goes to an Image once it is known to be a regular file, or a link to one.
 */
Singleton {
    id: root

    /** Path to whether it is a regular file. Replaced as a whole, so whoever asked looks again. */
    property var known: ({})
    /** When a path was found missing: it may be there by the next time someone asks. Not watched. */
    readonly property var missedAt: ({})
    readonly property var queue: []
    /** Paths in the queue or being looked at. */
    readonly property var waiting: ({})
    readonly property int maxKnown: 500

    /**
     * What an Image may load for a reference from outside: a file URL made from the very path that was checked, "" when there is
     * nothing safe, null while a path is being checked. Web addresses pass; other schemes and theme icons are the caller's to handle.
     */
    function check(ref) {
        const text = String(ref || "");
        if (/^(https?|data):/i.test(text))
            return text;
        const path = pathOf(text);
        if (path.length === 0)
            return "";
        let url;
        try {
            url = "file://" + path.split("/").map(encodeURIComponent).join("/");
        } catch (e) {
            return "";
        }
        const ok = known[path];
        if (ok)
            return url;
        if (ok === undefined || Date.now() - missedAt[path] > 2000)
            ask(path);
        return ok === undefined ? null : "";
    }

    /** The absolute path in "/a b", "file:///a%20b" or "image://icon//a b", "" when there is none. */
    function pathOf(ref) {
        let path = ref.replace(/^image:\/\/icon\/(?=\/)/, "");
        if (/^file:/i.test(path)) {
            path = path.replace(/^file:(\/\/(localhost)?(?=\/))?/i, "").replace(/[?#][^]*$/, "");
            if (/^\/\/[^\/]/.test(path))  // on another machine
                return "";
            try {
                path = decodeURIComponent(path.replace(/%(?![0-9a-f]{2})/gi, "%25"));
            } catch (e) {
                return "";
            }
        }
        return path[0] === "/" && path.length < 4096 && path.indexOf("\0") < 0 ? path.replace(/^\/+/, "/") : "";
    }

    /** A name that can only mean an icon of the theme: with these characters it could lead to a file instead. */
    function isThemeName(name) {
        return name.length > 0 && !/[\/?#%]/.test(name);
    }

    /** The icon for a name another program made up, a stand-in when the theme has none. */
    function themed(name, fallback) {
        return Quickshell.iconPath(isThemeName(name) ? name : fallback, fallback);
    }

    /** A tray item's or menu entry's icon. Quickshell packs a name, a path or a name with the app's own folder into the address. */
    function trayIcon(icon) {
        const address = String(icon || "");
        if (address.indexOf("image://icon/") !== 0)
            return address;
        const [name, dir] = address.substring(13).split("?path=", 2);
        if (isThemeName(name)) {
            const found = Quickshell.iconPath(name, true);
            if (found.length)
                return found;
        }
        const file = name.substring(name.lastIndexOf("/") + 1);
        const places = name[0] === "/" ? [name] : [];
        if (dir && file.length)
            for (const end of ["", ".png", ".svg", ".xpm", ".ico"])
                places.push(dir.replace(/\/+$/, "") + "/" + file + end);
        const url = places.map(p => check(p)).find(u => u !== "");
        if (url !== undefined)
            return url || "";
        return Quickshell.iconPath("application-x-executable", true);
    }

    function ask(path) {
        if (waiting[path])
            return;
        waiting[path] = true;
        queue.push(path);
        Qt.callLater(next);
    }

    function next() {
        if (proc.running || queue.length === 0)
            return;
        proc.asked = queue.splice(0, 100);
        proc.command = ["timeout", "-s", "KILL", "3", "sh", "-c", 'for f; do [ -f "$f" ] && echo 1 || echo 0; done', "sh"].concat(proc.asked);
        proc.running = true;
    }

    /** One run for everything asked meanwhile. No answer, from a dead network folder say, counts as no file. */
    Process {
        id: proc
        property var asked: []
        property var said: []
        stdout: StdioCollector { id: answers }
        onExited: said = answers.text.split("\n")
        onRunningChanged: {
            if (running)
                return;
            const all = Object.keys(root.known);
            const now = {};
            all.forEach((path, i) => {
                if (i >= all.length - root.maxKnown)
                    now[path] = root.known[path];
                else
                    delete root.missedAt[path];
            });
            let changed = false;
            asked.forEach((path, i) => {
                const ok = said[i] === "1";
                changed = changed || now[path] !== ok;
                now[path] = ok;
                delete root.waiting[path];
                if (ok)
                    delete root.missedAt[path];
                else
                    root.missedAt[path] = Date.now();
            });
            said = [];
            if (changed)
                root.known = now;
            Qt.callLater(root.next);
        }
    }
}
