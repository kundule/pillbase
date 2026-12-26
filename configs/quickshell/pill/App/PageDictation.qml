pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import "../Singletons"
import "app.js" as App

/**
 * Dictation (from Lumen, see Singletons/Dictate.qml): set it up, switch it on, pick the engine and mic,
 * and read back what you said. Setup runs in the Dictate singleton, so it keeps going after Settings closes.
 */
AppPage {
    id: page
    pageId: "dictation"
    tabs: ["Dictation", "Vocabulary"]

    /** Input sources from PipeWire, the system default first. */
    property var micOptions: [{ label: "System default", value: "default" }]

    function refreshMics() {
        micProc.running = false;
        micProc.running = true;
    }

    Process {
        id: micProc
        command: ["sh", "-c", "pactl -f json list sources 2>/dev/null"]
        stdout: StdioCollector {
            onStreamFinished: {
                const out = [{ label: "System default", value: "default" }];
                try {
                    for (const src of JSON.parse(this.text)) {
                        if (!src.name || src.name.indexOf(".monitor") >= 0)
                            continue;
                        if ((src.properties || {})["device.class"] === "monitor")
                            continue;
                        out.push({ label: src.description || src.name, value: src.name });
                    }
                } catch (e) {}
                if (Flags.dictateMic !== "default" && !out.some(o => o.value === Flags.dictateMic))
                    out.push({ label: "Saved mic (not connected)", value: Flags.dictateMic });
                page.micOptions = out;
            }
        }
    }

    Component.onCompleted: {
        Dictate.recheck();
        refreshMics();
    }

    function ago(t) {
        const d = (Date.now() - t) / 1000;
        if (d < 60)
            return "just now";
        if (d < 3600)
            return Math.floor(d / 60) + " min ago";
        if (d < 86400)
            return Math.floor(d / 3600) + " h ago";
        return Qt.formatDateTime(new Date(t), "d MMM, hh:mm");
    }

    readonly property string engineSub: {
        if (!Dictate.whisperBuilt && Flags.dictateEngine === "whisper")
            return "Whisper isn't built on this computer, so Parakeet runs instead";
        if (Dictate.engine.length > 0 && Dictate.engine !== Flags.dictateEngine)
            return "Running " + Dictate.engine + ": " + Dictate.engineNote;
        return Flags.dictateEngine === "whisper"
            ? "Most accurate, runs on the graphics card (~2–3 GB while loaded, unloads after 10 min unused)"
            : "Lighter and quick, runs on the processor (~1 GB)";
    }

    AppGroup {
        tab: "Dictation"
        title: "Set up"
        hint: "Everything runs on this computer; nothing you say is sent anywhere"

        AppRow {
            label: Dictate.setupRunning ? "Setting up…" : Dictate.installed ? "Ready" : "Not set up yet"
            sub: Dictate.setupRunning ? Dictate.setupLine
                : Dictate.setupFailed ? "Setup stopped: " + Dictate.setupLine
                : Dictate.installed ? (Dictate.whisperBuilt ? "Both engines are installed" : "Parakeet is installed; set up again for Whisper on the graphics card")
                : "Downloads the speech models (about 2 GB) and builds Whisper for your graphics card. Takes a few minutes"
            key: "dictation.setup"

            Row {
                spacing: 8 * page.s

                AppButton {
                    small: true
                    visible: Dictate.setupRunning || Dictate.setupFailed
                    text: "Log"
                    onClicked: Quickshell.execDetached(["env", "-u", "MALLOC_CONF", "xdg-open", Dictate.setupLog])
                }
                AppButton {
                    small: true
                    visible: !Dictate.setupRunning && !Dictate.whisperBuilt
                    text: "Processor only"
                    onClicked: Dictate.runSetup(true)
                }
                AppButton {
                    kind: "primary"
                    visible: !Dictate.setupRunning && !(Dictate.installed && Dictate.whisperBuilt)
                    text: Dictate.setupFailed ? "Try again" : Dictate.installed ? "Add Whisper" : "Set up"
                    onClicked: Dictate.runSetup(false)
                }
            }
        }
    }

    AppGroup {
        tab: "Dictation"
        title: "Dictation"
        visible: page.currentTab === "Dictation" && (Dictate.installed)

        AppRow {
            label: "Dictation"
            sub: "Hold " + Dictate.keyLabel + " and talk; let go to paste the words where you're typing. Tap it twice to keep listening hands-free, then once more to finish"
            key: "dictation.enabled"
            clickable: true
            onClicked: Flags.dictateEnabled = !Flags.dictateEnabled
            AppToggle {
                checked: Flags.dictateEnabled
                onToggled: on => Flags.dictateEnabled = on
            }
        }

        AppRow {
            label: "Engine"
            sub: page.engineSub
            key: "dictation.engine"
            AppSeg {
                options: [
                    { label: "Whisper", value: "whisper" },
                    { label: "Parakeet", value: "parakeet" }
                ]
                value: Flags.dictateEngine
                onPicked: v => Flags.dictateEngine = v
            }
        }

        AppRow {
            label: "Microphone"
            sub: "If the one you pick isn't connected, the built-in mic is used"
            key: "dictation.mic"
            AppSelect {
                minWidth: 240
                options: page.micOptions
                value: Flags.dictateMic
                onPicked: v => Flags.dictateMic = v
            }
        }

        AppRow {
            label: "Key"
            sub: Dictate.keyLabel + ". Change it on the Keybinds page (the binds that call quickshell:dictate)"
            key: "dictation.key"
            AppButton {
                small: true
                text: "Keybinds"
                onClicked: App.open("keybinds")
            }
        }
    }

    AppGroup {
        tab: "Dictation"
        title: "Words"
        visible: page.currentTab === "Dictation" && (Dictate.installed && Dictate.takes > 0)

        AppRow {
            label: Dictate.todayWords + " today · " + Dictate.totalWords + " in all"
            sub: Dictate.takes + " takes, about " + Dictate.minutesSaved + " min of typing saved"
            key: "dictation.stats"
        }
    }

    AppGroup {
        tab: "Dictation"
        title: "History"
        hint: "Newest first. Copy puts a take back on the clipboard"
        visible: page.currentTab === "Dictation" && Dictate.installed && Dictate.history.length > 0

        Repeater {
            model: Dictate.history.slice(0, 40)

            delegate: AppRow {
                required property var modelData
                label: modelData.text.length > 90 ? modelData.text.slice(0, 90) + "…" : modelData.text
                sub: page.ago(modelData.t) + " · " + modelData.words + " word" + (modelData.words === 1 ? "" : "s")

                Row {
                    spacing: 8 * page.s
                    AppButton {
                        small: true
                        text: "Copy"
                        onClicked: {
                            Dictate.copyText(modelData.text);
                            App.toast("Copied");
                        }
                    }
                    AppButton {
                        small: true
                        text: "Delete"
                        onClicked: Dictate.removeHistory(modelData.t)
                    }
                }
            }
        }

        AppRow {
            label: "Clear history"
            sub: "Your word count stays"
            key: "dictation.clear"
            AppButton {
                small: true
                text: "Clear"
                onClicked: Dictate.wipeHistory()
            }
        }
    }

    // ── Vocabulary (from Lumen's Vocab.qml) ──
    /**
     * Names and terms the model gets wrong, each with the ways it mishears them ("forms"). Dictation swaps a form
     * for the real spelling before pasting, and passes the words to Whisper as hints. A form made only of everyday
     * English ("April", "I know") would rewrite normal speech, so it is skipped unless you choose to use it.
     * Teaching: say the word `goal` times on the dictation key; each take comes back raw (Dictate.teaching) as a form.
     * The list is vocab.json in the dictation data folder; every save tells the service to reload it.
     */
    readonly property string vocabPath: Dictate.svcDir + "/vocab.json"
    readonly property int goal: 3
    /** [{ word, heard: [forms], pinned: [everyday forms used anyway] }] */
    property var words: []
    property string current: ""
    property bool teachingNow: false
    property var teachHeard: []
    property int teachTakes: 0
    property string lastHeard: ""
    property string addText: ""
    property bool addWarn: false
    property string query: ""

    property var common: ({})
    readonly property var contractions: ["i'm", "i've", "i'll", "i'd", "don't", "can't", "won't", "it's", "isn't", "didn't", "doesn't", "wasn't", "aren't", "weren't", "couldn't", "wouldn't", "shouldn't", "haven't", "hasn't", "hadn't", "you're", "you'll", "you've", "you'd", "we're", "we'll", "we've", "they're", "they'll", "they've", "that's", "there's", "what's", "let's", "he's", "she's", "who's", "here's"]

    FileView {
        path: Dictate.svcDir + "/common-words.txt"
        printErrors: false
        onLoaded: {
            const set = {};
            for (const w of text().split("\n"))
                if (w.trim().length)
                    set[w.trim().toLowerCase()] = true;
            for (const c of page.contractions)
                set[c] = true;
            page.common = set;
        }
    }

    function norm(s) {
        return s.toLowerCase().replace(/-/g, " ").replace(/[^\w' ]+/g, " ").replace(/\s+/g, " ").trim();
    }
    function isCommon(phrase) {
        const ws = page.norm(phrase).split(" ").filter(w => w.length);
        return ws.length > 0 && ws.every(w => page.common[w] === true || page.common[w.replace(/'/g, "")] === true);
    }
    function isPinned(entry, form) {
        const k = page.norm(form);
        return (entry.pinned || []).some(p => page.norm(p) === k);
    }
    function skipped(entry, form) {
        return page.isCommon(form) && !page.isPinned(entry, form);
    }
    function indexOfWord(w) {
        const k = w.trim().toLowerCase();
        for (let i = 0; i < page.words.length; i++)
            if (page.words[i].word.toLowerCase() === k)
                return i;
        return -1;
    }
    readonly property var currentEntry: {
        const i = page.indexOfWord(page.current);
        return i >= 0 ? page.words[i] : null;
    }

    /** Fuzzy match over words and their forms: every query letter in order, runs and word starts score higher. */
    function fuzzy(q, s) {
        q = q.toLowerCase();
        s = s.toLowerCase();
        let score = 0, run = 0, si = 0;
        for (let qi = 0; qi < q.length; qi++) {
            const c = q[qi];
            if (c === " ")
                continue;
            const at = s.indexOf(c, si);
            if (at < 0)
                return -1;
            run = at === si ? run + 1 : 1;
            score += 1 + run * 2 + (at === 0 ? 6 : 0) + (at > 0 && /[\s\-]/.test(s[at - 1]) ? 3 : 0) - Math.min(3, at - si) * 0.5;
            si = at + 1;
        }
        return score;
    }
    readonly property var shown: {
        const byName = (a, b) => a.word.localeCompare(b.word, undefined, { sensitivity: "base" });
        const q = page.query.trim();
        if (q.length === 0)
            return page.words.slice().sort(byName);
        const scored = [];
        for (const w of page.words) {
            let best = page.fuzzy(q, w.word);
            for (const h of w.heard)
                best = Math.max(best, page.fuzzy(q, h) - 2);
            if (best >= 0)
                scored.push({ w: w, sc: best });
        }
        scored.sort((a, b) => b.sc - a.sc || byName(a.w, b.w));
        return scored.map(x => x.w);
    }

    function formsSub(entry) {
        if (entry.heard.length === 0)
            return "No mishearings yet: Whisper gets it as a hint";
        const skip = entry.heard.filter(h => page.skipped(entry, h)).length;
        return entry.heard.length + " form" + (entry.heard.length === 1 ? "" : "s") + ": " + entry.heard.slice(0, 4).join(", ")
            + (entry.heard.length > 4 ? "…" : "") + (skip > 0 ? " (" + skip + " skipped)" : "");
    }

    function resetTeach() {
        page.teachingNow = false;
        page.teachHeard = [];
        page.teachTakes = 0;
        page.lastHeard = "";
        doneTimer.stop();
    }

    /** The Teach button by the add field: an existing word just opens; everyday English asks once. */
    function submitAdd() {
        const w = page.addText.trim();
        if (w.length === 0)
            return;
        const i = page.indexOfWord(w);
        if (i >= 0) {
            page.current = page.words[i].word;
            page.addText = "";
            addField.text = "";
            return;
        }
        if (page.isCommon(w) && !page.addWarn) {
            page.addWarn = true;
            return;
        }
        page.startTeach(w);
        page.addText = "";
        addField.text = "";
        page.addWarn = false;
    }

    function startTeach(word) {
        const w = word.trim();
        if (w.length === 0)
            return;
        const i = page.indexOfWord(w);
        page.resetTeach();
        page.current = i >= 0 ? page.words[i].word : w;
        page.teachHeard = i >= 0 ? page.words[i].heard.slice() : [];
        page.teachingNow = true;
    }

    function addHeard(text) {
        const t = text.replace(/[.,!?;:]+$/, "").trim();
        if (t.length === 0)
            return;
        page.lastHeard = t;
        const k = t.toLowerCase();
        if (k !== page.current.toLowerCase() && !page.teachHeard.some(h => h.toLowerCase() === k))
            page.teachHeard = page.teachHeard.concat([t]);
        page.teachTakes += 1;
        if (page.teachTakes >= page.goal)
            doneTimer.restart();
    }

    function saveTeach() {
        if (!page.teachingNow)
            return;
        doneTimer.stop();
        const next = page.words.slice();
        const i = page.indexOfWord(page.current);
        const entry = { word: page.current, heard: page.teachHeard, pinned: i >= 0 ? (next[i].pinned || []) : [] };
        if (i >= 0)
            next[i] = entry;
        else
            next.push(entry);
        page.commit(next);
        const w = page.current;
        page.resetTeach();
        page.current = w;
        App.toast("Saved " + w);
    }

    function cancelTeach() {
        const known = page.indexOfWord(page.current) >= 0;
        page.resetTeach();
        if (!known)
            page.current = "";
    }

    function removeWord(word) {
        const i = page.indexOfWord(word);
        if (i < 0)
            return;
        const next = page.words.slice();
        next.splice(i, 1);
        page.commit(next);
        if (page.current.toLowerCase() === word.toLowerCase())
            page.current = "";
    }

    function removeForm(form) {
        const i = page.indexOfWord(page.current);
        if (i < 0)
            return;
        const e = page.words[i];
        const k = page.norm(form);
        const next = page.words.slice();
        next[i] = { word: e.word, heard: e.heard.filter(h => page.norm(h) !== k), pinned: (e.pinned || []).filter(p => page.norm(p) !== k) };
        page.commit(next);
    }

    function togglePin(form) {
        const i = page.indexOfWord(page.current);
        if (i < 0 || !page.isCommon(form))
            return;
        const e = page.words[i];
        const k = page.norm(form);
        const pinned = (e.pinned || []).filter(p => page.norm(p) !== k);
        if (!page.isPinned(e, form))
            pinned.push(form);
        const next = page.words.slice();
        next[i] = { word: e.word, heard: e.heard.slice(), pinned: pinned };
        page.commit(next);
    }

    function commit(arr) {
        page.words = arr;
        vocabWriter.setText(JSON.stringify({ words: arr }, null, 2) + "\n");
    }

    function parse(text) {
        try {
            const d = JSON.parse(text);
            const arr = Array.isArray(d) ? d : (d.words || []);
            return arr.map(w => typeof w === "string" ? { word: w, heard: [] } : w)
                .filter(w => w && w.word && String(w.word).trim().length > 0)
                .map(w => ({ word: String(w.word).trim(), heard: (w.heard || []).map(String), pinned: (w.pinned || []).map(String) }));
        } catch (e) {
            return [];
        }
    }

    /** Import merges: new words are added, words already here gain any new forms, nothing is lost. */
    function merge(incoming) {
        const next = page.words.map(w => ({ word: w.word, heard: w.heard.slice(), pinned: (w.pinned || []).slice() }));
        let added = 0, grew = 0;
        for (const w of incoming) {
            const cur = next.find(x => x.word.toLowerCase() === w.word.toLowerCase());
            if (!cur) {
                next.push({ word: w.word, heard: w.heard.slice(), pinned: w.pinned.slice() });
                added++;
                continue;
            }
            let more = false;
            for (const h of w.heard)
                if (!cur.heard.some(x => x.toLowerCase() === h.toLowerCase())) {
                    cur.heard.push(h);
                    more = true;
                }
            for (const p of w.pinned)
                if (!cur.pinned.some(x => x.toLowerCase() === p.toLowerCase()))
                    cur.pinned.push(p);
            if (more)
                grew++;
        }
        page.commit(next);
        return { added: added, grew: grew };
    }

    function plural(n, one) {
        return n + " " + one + (n === 1 ? "" : "s");
    }

    Timer {
        id: doneTimer
        interval: 700
        onTriggered: page.saveTeach()
    }

    Connections {
        target: Dictate
        function onHeard(text) {
            if (page.teachingNow)
                page.addHeard(text);
        }
    }

    /** Takes are transcribed raw for the trainer only while it is open and teaching. */
    Binding {
        target: Dictate
        property: "teaching"
        value: page.teachingNow && page.currentTab === "Vocabulary" && page.visible
    }
    Component.onDestruction: Dictate.teaching = false

    FileView {
        id: vocabFile
        path: page.vocabPath
        blockLoading: true
        watchChanges: true
        printErrors: false
        onLoaded: page.words = page.parse(text())
        onFileChanged: reload()
    }

    FileView {
        id: vocabWriter
        path: page.vocabPath
        atomicWrites: true
        printErrors: false
        onSaved: Dictate.send({ cmd: "reload" })
        onSaveFailed: err => App.toast("Couldn't save the vocabulary", "error")
    }

    Process {
        id: exportPick
        command: ["zenity", "--file-selection", "--save", "--title=Export vocabulary", "--filename=" + Dictate.home + "/pillbase-vocabulary.json", "--file-filter=Vocabulary (*.json) | *.json"]
        stdout: StdioCollector {
            onStreamFinished: {
                let path = this.text.trim();
                if (path.length === 0)
                    return;
                if (!/\.json$/i.test(path))
                    path += ".json";
                exportWrite.target = path;
                exportWrite.command = ["sh", "-c", "printf '%s\n' \"$2\" > \"$1\"", "_", path,
                    JSON.stringify({ format: "lumen-vocabulary", version: 1, words: page.words }, null, 2)];
                exportWrite.running = true;
            }
        }
    }
    Process {
        id: exportWrite
        property string target: ""
        onExited: code => App.toast(code === 0 ? "Exported " + page.plural(page.words.length, "word") : "Couldn't write " + target, code === 0 ? "" : "error")
    }
    Process {
        id: importPick
        command: ["zenity", "--file-selection", "--title=Import vocabulary", "--filename=" + Dictate.home + "/", "--file-filter=Vocabulary (*.json) | *.json", "--file-filter=All files | *"]
        stdout: StdioCollector {
            onStreamFinished: {
                const path = this.text.trim();
                if (path.length === 0)
                    return;
                importRead.command = ["cat", "--", path];
                importRead.running = true;
            }
        }
    }
    Process {
        id: importRead
        stdout: StdioCollector {
            onStreamFinished: {
                const incoming = page.parse(this.text);
                if (incoming.length === 0) {
                    App.toast("That file has no vocabulary in it", "error");
                    return;
                }
                const r = page.merge(incoming);
                App.toast(r.added === 0 && r.grew === 0 ? "Everything in that file was already here"
                    : "Added " + page.plural(r.added, "word") + (r.grew > 0 ? ", sharpened " + r.grew : ""));
            }
        }
    }

    readonly property string teachStatus: {
        if (!Flags.dictateEnabled)
            return "Turn dictation on (Dictation tab) to teach words";
        if (!Dictate.ready)
            return "The speech model is loading…";
        if (Dictate.live)
            return "Listening…";
        if (Dictate.state === "working")
            return "Working it out…";
        const heard = page.lastHeard.length > 0
            ? "Heard “" + page.lastHeard + "”" + (page.isCommon(page.lastHeard) ? " (everyday English, skipped unless you use it). " : ". ")
            : "";
        if (page.teachTakes >= page.goal)
            return heard + "Got it";
        return heard + (page.teachTakes === 0 ? "Hold " + Dictate.keyLabel + " and say it" : "Say it once more") + " (" + page.teachTakes + " of " + page.goal + ")";
    }

    AppGroup {
        tab: "Vocabulary"
        title: "Teach a word"
        hint: "Names and terms it gets wrong. Say each one three times so it learns how it mishears you"

        AppRow {
            visible: !page.teachingNow
            label: "Word"
            sub: page.addWarn ? "“" + page.addText.trim() + "” is everyday English, so the model should already know it. Teach it anyway?"
                : "The exact spelling you want typed"
            key: "dictation.vocab.add"
            Row {
                spacing: 8 * page.s
                AppField {
                    id: addField
                    fieldWidth: 200
                    placeholder: "e.g. Pillbase"
                    onEdited: t => {
                        page.addText = t;
                        page.addWarn = false;
                    }
                    onAccepted: t => {
                        if (addField.input.activeFocus)
                            page.submitAdd();
                    }
                }
                AppButton {
                    kind: "primary"
                    enabled: page.addText.trim().length > 0
                    text: page.addWarn ? "Teach anyway" : page.indexOfWord(page.addText) >= 0 ? "Open" : "Teach"
                    onClicked: page.submitAdd()
                }
            }
        }

        AppRow {
            visible: page.teachingNow
            label: "Teaching “" + page.current + "”"
            sub: page.teachStatus
            Row {
                spacing: 8 * page.s
                AppButton {
                    small: true
                    text: "Cancel"
                    onClicked: page.cancelTeach()
                }
                AppButton {
                    kind: "primary"
                    small: true
                    enabled: page.teachTakes > 0
                    text: "Save"
                    onClicked: page.saveTeach()
                }
            }
        }
    }

    AppGroup {
        tab: "Vocabulary"
        visible: page.currentTab === "Vocabulary" && (page.currentEntry !== null && !page.teachingNow)
        title: page.currentEntry ? "“" + page.currentEntry.word + "”" : ""
        hint: "How it has misheard this word. Everyday-English forms are skipped so normal sentences stay as spoken"

        Repeater {
            model: page.currentEntry ? page.currentEntry.heard : []
            delegate: AppRow {
                required property var modelData
                readonly property bool everyday: page.isCommon(modelData)
                readonly property bool used: !page.skipped(page.currentEntry, modelData)
                label: modelData
                sub: !everyday ? "Swapped for " + page.currentEntry.word
                    : used ? "Everyday English, swapped anyway" : "Everyday English, skipped"
                Row {
                    spacing: 8 * page.s
                    AppButton {
                        small: true
                        visible: everyday
                        text: used ? "Skip it" : "Use anyway"
                        onClicked: page.togglePin(modelData)
                    }
                    AppButton {
                        small: true
                        text: "Remove"
                        onClicked: page.removeForm(modelData)
                    }
                }
            }
        }

        AppRow {
            label: "This word"
            sub: "Teach it more takes, or drop it"
            Row {
                spacing: 8 * page.s
                AppButton {
                    small: true
                    text: "Close"
                    onClicked: page.current = ""
                }
                AppButton {
                    small: true
                    text: "Remove word"
                    onClicked: page.removeWord(page.currentEntry.word)
                }
                AppButton {
                    kind: "primary"
                    small: true
                    text: "Teach more"
                    onClicked: page.startTeach(page.currentEntry.word)
                }
            }
        }
    }

    AppGroup {
        tab: "Vocabulary"
        title: "Your words"
        hint: page.words.length === 0 ? "Nothing yet. Words you teach show up here" : page.plural(page.words.length, "word")

        AppRow {
            visible: page.words.length > 6
            label: "Search"
            AppField {
                fieldWidth: 200
                placeholder: "Word or how it's misheard"
                onEdited: t => page.query = t
            }
        }

        Repeater {
            model: page.shown
            delegate: AppRow {
                required property var modelData
                label: modelData.word
                sub: page.formsSub(modelData)
                clickable: true
                onClicked: page.current = page.current === modelData.word ? "" : modelData.word
                Row {
                    spacing: 8 * page.s
                    AppButton {
                        small: true
                        text: page.current === modelData.word ? "Close" : "Open"
                        onClicked: page.current = page.current === modelData.word ? "" : modelData.word
                    }
                    AppButton {
                        small: true
                        text: "Delete"
                        onClicked: page.removeWord(modelData.word)
                    }
                }
            }
        }

        AppRow {
            label: "Move between computers"
            sub: "Export to a file, import on the other machine. Importing merges and never loses words"
            key: "dictation.vocab.io"
            Row {
                spacing: 8 * page.s
                AppButton {
                    small: true
                    text: "Import"
                    onClicked: importPick.running = true
                }
                AppButton {
                    small: true
                    enabled: page.words.length > 0
                    text: "Export"
                    onClicked: exportPick.running = true
                }
            }
        }
    }
}
