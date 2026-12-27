pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

/**
 * Steam Workshop for Wallpaper Engine through the ricelin-steam helper (github.com/kundule/pillbase-steam): one
 * `ricelin-steam session` runs while the Workshop tab is open (hold/release) and until its downloads finish, so
 * Steam shows "Playing Wallpaper Engine" only then. Downloads land in the normal workshop folder, which
 * wallpaper-we.sh already scans: a finished one refreshes Walls so it appears in Pick.
 */
Singleton {
    id: root

    /** "missing" (helper not installed), "idle", "starting", "ready" or "error" (Steam not running / logged out) */
    property string state: "idle"
    property string errorText: ""
    property string persona: ""

    /** id -> true for the account's subscriptions; id -> folder for what Steam has installed */
    property var subscribed: ({})
    property var installed: ({})
    /** id -> { status: subscribing|downloading|installed|error, progress, message, requiredBy } */
    property var downloads: ({})
    /** Steam id of a creator -> name, filled in as Steam loads them after a search */
    property var names: ({})

    /** Search state; the tab edits these and calls search () */
    property string query: ""
    property string sort: "trend"
    property string kind: "all"
    property bool mature: false
    property int page: 1
    readonly property int perPage: 50
    property var results: []
    property int total: 0
    property bool searching: false
    property string searchError: ""
    /** whether a search ran with text: a browse total is the whole Workshop, not a match count */
    property bool searchedText: false

    /** Required items (Steam children) of the selected item: id -> { title, installed } */
    property var required: ({})

    readonly property var matureTags: ["Mature", "Questionable", "NSFW", "Partial Nudity", "Nudity", "Gore"]
    readonly property var sorts: ({ trend: 3, top: 0, newest: 1, subscribed: 9, updated: 21 })
    /** Wallpaper Engine's genre tags, spelled as on the Workshop */
    readonly property var genres: ["Abstract", "Animal", "Anime", "Cartoon", "CGI", "Cyberpunk", "Fantasy", "Game", "Girls", "Guys",
        "Landscape", "Medieval", "Memes", "MMD", "Music", "Nature", "Pixel art", "Relaxing", "Retro", "Sci-Fi", "Sports",
        "Technology", "Television", "Vehicle", "Unspecified"]

    /** "only", "hide" or "" for a genre */
    function genreState(g) {
        return (Flags.wsGenresOnly || []).includes(g) ? "only" : (Flags.wsGenresHide || []).includes(g) ? "hide" : "";
    }
    /** Sets a genre to "only", "hide" or "" (saved); the change searches again from page 1 */
    function setGenre(g, st) {
        Flags.wsGenresOnly = (Flags.wsGenresOnly || []).filter(x => x !== g).concat(st === "only" ? [g] : []);
        Flags.wsGenresHide = (Flags.wsGenresHide || []).filter(x => x !== g).concat(st === "hide" ? [g] : []);
    }
    /** Click cycle: off -> only -> hide -> off */
    function cycleGenre(g) {
        const st = genreState(g);
        setGenre(g, st === "" ? "only" : st === "only" ? "hide" : "");
    }
    function clearGenres() {
        Flags.wsGenresOnly = [];
        Flags.wsGenresHide = [];
    }

    /** Any change to the genre lists (a chip, Clear, Undo, the flags file) searches again while the tab is open */
    Connections {
        target: Flags
        function onWsGenresOnlyChanged() { genreSearch.restart(); }
        function onWsGenresHideChanged() { genreSearch.restart(); }
    }
    Timer {
        id: genreSearch
        interval: 50
        onTriggered: if (root.holders > 0) root.search(1)
    }
    readonly property int activeDownloads: {
        let n = 0;
        for (const id in downloads) {
            const st = downloads[id].status;
            if (st === "subscribing" || st === "downloading")
                n++;
        }
        return n;
    }

    property int holders: 0
    property int reqCounter: 0
    property var callbacks: ({})
    property var queued: []

    function hold() {
        holders++;
        ensure();
    }

    function release() {
        holders = Math.max(0, holders - 1);
        maybeStop();
    }

    function ensure() {
        if (state === "missing" || restartProc.running)
            return;
        if (!proc.running) {
            state = "starting";
            errorText = "";
            again.stop();
            startedAt = Date.now();
            quitting = false;
            proc.running = true;
        }
    }

    function maybeStop() {
        if (holders === 0 && activeDownloads === 0 && proc.running) {
            quitting = true;
            send("quit", {});
        }
    }

    /** Helper runs in a row that ended by themselves within ten seconds; the third is reported instead of started again */
    property int quickExits: 0
    property double startedAt: 0
    /** true once we asked the running helper to end */
    property bool quitting: false

    Timer {
        id: again
        interval: 1500
        onTriggered: {
            if (root.holders > 0)
                root.ensure();
            else
                root.state = "idle";
        }
    }

    onActiveDownloadsChanged: if (activeDownloads === 0) maybeStop()

    /** Retry after Steam was started (or Try again) */
    function retry() {
        if (proc.running)
            return;
        ensure();
    }

    /** true while restartSteam() runs (Steam shutting down, then starting again) */
    property bool restarting: false

    /** Steam's sign-in went stale (it refuses subscribes with Generic after a VPN or network change): restart it */
    function restartSteam() {
        if (restarting)
            return;
        restarting = true;
        // our helper holds a Steam connection: end it first so Steam can exit
        queued = [];
        quitting = true;
        if (proc.running)
            proc.running = false;
        restartProc.running = true;
    }

    function startSteam() {
        Quickshell.execDetached(["env", "-u", "MALLOC_CONF", "steam", "-silent"]);
        retryTimer.restart();
    }

    function send(cmd, args, cb) {
        const req = ++reqCounter;
        const msg = Object.assign({ req: req, cmd: cmd }, args || {});
        if (cb) {
            const c = callbacks;
            c[req] = cb;
            callbacks = c;
        }
        const line = JSON.stringify(msg) + "\n";
        if (state === "ready")
            proc.write(line);
        else
            queued.push(line);
    }

    function handle(line) {
        let m;
        try {
            m = JSON.parse(line);
        } catch (e) {
            return;
        }
        if (m.event === "ready") {
            state = "ready";
            persona = m.persona || "";
            const lines = queued;
            queued = [];
            for (const l of lines)
                proc.write(l);
            refreshInventory();
            if (results.length === 0 && !searching)
                search(1);
            return;
        }
        if (m.event === "error") {
            state = "error";
            errorText = m.message || "Steam is not available";
            return;
        }
        if (m.event === "names") {
            names = Object.assign({}, names, m.names || {});
            return;
        }
        if (m.event === "download") {
            onDownload(m);
            return;
        }
        if (m.req !== undefined) {
            const cb = callbacks[m.req];
            if (cb) {
                const c = callbacks;
                delete c[m.req];
                callbacks = c;
                cb(m.ok === true, m.ok ? m.data : (m.error || "failed"));
            }
        }
    }

    /** Steam answers a subscribe with Generic / NoConnection when its sign-in went stale; a restart fixes it */
    function staleLogin(message) {
        return /subscribe failed: (Generic|NoConnection|Timeout|ServiceUnavailable|NotLoggedOn)/.test(message || "");
    }

    function onDownload(m) {
        const d = Object.assign({}, downloads);
        const stale = m.status === "error" && staleLogin(m.message);
        const message = stale
            ? "Steam refused it (" + m.message.replace("subscribe failed: ", "") + "): its sign-in has gone stale, which happens after a VPN or network change. Restart Steam, then try again."
            : m.message || "";
        d[m.id] = { status: m.status, progress: m.progress || 0, message: message, requiredBy: m.required_by || "", needsRestart: stale };
        downloads = d;
        if (m.status === "installed") {
            installed = Object.assign({}, installed, { [m.id]: m.folder });
            subscribed = Object.assign({}, subscribed, { [m.id]: true });
            Walls.refresh();
            if (required[m.id])
                required = Object.assign({}, required, { [m.id]: Object.assign({}, required[m.id], { installed: true }) });
        }
    }

    function refreshInventory() {
        send("inventory", {}, (ok, data) => {
            if (!ok)
                return;
            const s = {};
            for (const id of data.subscribed || [])
                s[id] = true;
            subscribed = s;
            installed = data.installed || {};
        });
    }

    /** Runs the current query; page defaults to 1 (a new search) */
    function search(p) {
        page = Math.max(1, p || 1);
        const tags = (kind === "scene" ? ["Scene"] : kind === "video" ? ["Video"] : kind === "web" ? ["Web"] : []).concat(Flags.wsGenresOnly || []);
        const excluded = ["Application"].concat(mature ? [] : matureTags, Flags.wsGenresHide || []);
        const q = query.trim();
        const params = { query: q, query_type: sorts[sort] !== undefined ? sorts[sort] : 3, days: 7, page: page, tags: tags, excluded_tags: excluded };
        searching = true;
        searchError = "";
        const asked = JSON.stringify(params);
        lastAsked = asked;
        send("search", params, (ok, data) => {
            if (asked !== lastAsked)
                return;
            searching = false;
            if (!ok) {
                searchError = String(data);
                return;
            }
            searchedText = q.length > 0 && !/^[0-9]+$/.test(q);
            total = data.total || 0;
            results = data.results || [];
        });
    }
    property string lastAsked: ""

    readonly property int pages: Math.max(1, Math.ceil(total / perPage))

    /** Looks up the titles of an item's required items for the detail panel */
    function loadRequired(item) {
        required = ({});
        const ids = (item && item.children) || [];
        if (ids.length === 0)
            return;
        const r = {};
        for (const id of ids)
            r[id] = { title: id, installed: installed[id] !== undefined };
        required = r;
        send("details", { ids: ids }, (ok, data) => {
            if (!ok)
                return;
            const out = Object.assign({}, required);
            for (const it of data.results || [])
                if (out[it.id])
                    out[it.id] = { title: it.title, installed: installed[it.id] !== undefined };
            required = out;
        });
    }

    function subscribe(id) {
        const d = Object.assign({}, downloads);
        d[id] = { status: "subscribing", progress: 0, message: "Subscribing...", requiredBy: "" };
        downloads = d;
        ensure();
        send("subscribe", { ids: [id] }, (ok, data) => {
            if (!ok)
                onDownload({ id: id, status: "error", message: String(data) });
        });
    }

    /** cb (ok, message) */
    function unsubscribe(id, cb) {
        send("unsubscribe", { ids: [id] }, (ok, data) => {
            const failed = !ok ? String(data) : (data.errors && data.errors[id]) ? String(data.errors[id]) : "";
            if (failed.length === 0) {
                const s = Object.assign({}, subscribed);
                delete s[id];
                subscribed = s;
                const i = Object.assign({}, installed);
                delete i[id];
                installed = i;
                const d = Object.assign({}, downloads);
                delete d[id];
                downloads = d;
                // Steam deletes the folder a moment later
                wallsRefresh.restart();
            }
            if (cb)
                cb(failed.length === 0, failed);
        });
    }

    /**
     * For the Pick tab's Manage panel: whether Steam has this item subscribed. Holds a session just for the
     * question; cb (ok, subscribed): ok is false when Steam is not available.
     */
    function checkItem(id, cb) {
        hold();
        send("inventory", { ids: [id] }, (ok, data) => {
            release();
            if (!ok)
                return cb(false, false);
            const sub = (data.subscribed || []).indexOf(id) >= 0;
            const s = Object.assign({}, subscribed);
            if (sub)
                s[id] = true;
            else
                delete s[id];
            subscribed = s;
            cb(true, sub);
        });
    }

    /** Unsubscribe from outside the Workshop tab: holds a session for it. cb (ok, message) */
    function unsubscribeHeld(id, cb) {
        hold();
        unsubscribe(id, (ok, msg) => {
            release();
            cb(ok, msg);
        });
    }

    /** Status of an item for the cards: "downloading", "installed", "subscribed", "error" or "" */
    function statusOf(id) {
        const d = downloads[id];
        if (d && (d.status === "subscribing" || d.status === "downloading"))
            return "downloading";
        if (installed[id] !== undefined)
            return "installed";
        if (d && d.status === "error")
            return "error";
        if (subscribed[id])
            return "subscribed";
        return "";
    }

    function creatorOf(item) {
        const w = item.workshop || {};
        return names[w.creator_id] || w.creator_name || "";
    }

    // shut Steam down, wait for it to go, start it again in the background
    Process {
        id: restartProc
        command: ["env", "-u", "MALLOC_CONF", "sh", "-c", "steam -shutdown >/dev/null 2>&1; for i in $(seq 60); do pgrep -x steam >/dev/null || break; sleep 0.5; done; setsid -f steam -silent >/dev/null 2>&1"]
        onExited: {
            // forget the stale-login errors so the buttons read Subscribe again
            const d = {};
            for (const id in root.downloads)
                if (!root.downloads[id].needsRestart)
                    d[id] = root.downloads[id];
            root.downloads = d;
            restartPoll.tries = 0;
            restartPoll.restart();
        }
    }

    // Steam needs a while to sign in again: reconnect every 5 s until the helper says ready (up to 2 min)
    Timer {
        id: restartPoll
        property int tries: 0
        interval: 5000
        repeat: true
        onTriggered: {
            if (root.state === "ready" || tries >= 24) {
                stop();
                root.restarting = false;
                return;
            }
            tries++;
            root.retry();
        }
    }

    Timer {
        id: retryTimer
        interval: 6000
        onTriggered: root.retry()
    }

    Timer {
        id: wallsRefresh
        interval: 3000
        onTriggered: Walls.refresh()
    }

    /** Looks again after WallEngine installed the helper; an open tab then connects */
    Connections {
        target: WallEngine
        enabled: root.state === "missing"
        function onJobChanged() {
            if (WallEngine.job.phase === "done")
                findProc.running = true;
        }
    }

    /** Whether the helper is installed: a missing binary makes the tab offer it */
    Process {
        id: findProc
        running: true
        command: ["sh", "-c", "command -v ricelin-steam >/dev/null 2>&1"]
        onExited: (code) => {
            if (code !== 0)
                root.state = "missing";
            else if (root.state === "missing") {
                root.state = "idle";
                if (root.holders > 0)
                    root.ensure();
            }
        }
    }

    Process {
        id: proc
        command: ["ricelin-steam", "session"]
        stdinEnabled: true
        stdout: SplitParser {
            onRead: (line) => root.handle(line)
        }
        onExited: (code) => {
            root.queued = [];
            // answer what was still waiting, so holders release and callers stop waiting
            const pending = root.callbacks;
            root.callbacks = ({});
            const why = root.state === "error" ? root.errorText : "Steam session ended";
            for (const req in pending)
                pending[req](false, why);
            root.searching = false;
            if (root.state !== "error" && root.state !== "missing")
                root.state = "idle";
            // a download the helper was watching keeps going in Steam; forget the progress we can no longer see
            const d = {};
            for (const id in root.downloads)
                if (root.downloads[id].status === "installed" || root.downloads[id].status === "error")
                    d[id] = root.downloads[id];
            root.downloads = d;
            root.quickExits = root.quitting || Date.now() - root.startedAt > 10000 ? 0 : root.quickExits + 1;
            if (root.holders === 0 || root.state !== "idle")
                return;
            if (root.quickExits === 0) {
                root.ensure();
            } else if (root.quickExits < 3) {
                root.state = "starting";
                again.restart();
            } else {
                root.state = "error";
                root.errorText = "The Workshop helper keeps stopping; \"ricelin-steam session\" in a terminal shows why";
            }
        }
    }
}
