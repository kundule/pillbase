pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import "../lib/languages.js" as Languages

/**
 * State behind the Ask AI surface: the highlighted text or the picture it is about, what the model is doing and its
 * answer as it streams in. The numbered actions run in textai.py, anything typed in askagent.py, which can also act.
 * Closing the surface stops the model, and with it any command still waiting for a yes.
 * Translating a part of the screen runs in textai.py too: what it reads there never reaches the agent or this conversation.
 */
Singleton {
    id: root

    readonly property string scripts: Quickshell.env("HOME") + "/.config/hypr/scripts/"
    readonly property string script: scripts + "textai.py"

    property string source: ""
    property string address: ""
    /**
     * Highlighted text stays readable long after it was let go, so only text highlighted in the last minute is taken by
     * itself. Older text waits here until the user asks for it.
     */
    property string older: ""
    property double highlightedAt: 0
    property double openedAt: 0
    property bool shown: false
    /** Path of the picture being asked about, and a number that makes the same path load again. */
    property string image: ""
    property int imageRev: 0
    property bool imageCopied: false
    property var models: []
    property var vision: []
    property string result: ""
    property string error: ""
    /** Key of the action that is running or produced the result; "custom" for a typed instruction. */
    property string action: ""
    property string instruction: ""
    /** What the agent did for this answer, one line each. */
    property var steps: []
    /** A command waiting for the user's yes, and one they can only run themselves. */
    property string confirm: ""
    /** The question over it and the word on its button; empty for a command. */
    property string confirmTitle: ""
    property string confirmGo: ""
    property double confirmAt: 0
    property string manual: ""
    /** Things found that fit equally well, for the user to choose from: {name, by, kind}. */
    property var picks: []
    property string why: ""
    property bool launched: false
    /** Earlier questions since the surface opened, so "open the second one" works. */
    property var history: []
    property var urls: []
    /** Whether this conversation has seen files, logs or selected text: then nothing goes to the web without a yes. */
    property bool seenPrivate: false

    /** Whether the running request came to an end by itself: an answer, an error or a stop. If not, it crashed. */
    property bool ended: false

    readonly property bool busy: runProc.running
    readonly property bool loading: grabProc.running
    readonly property string model: {
        const from = image.length > 0 ? vision : models;
        return from.indexOf(Flags.aiModel) >= 0 ? Flags.aiModel : (from[0] || "");
    }

    /** Closing keeps the conversation this long, so opening again picks it up. In memory only. */
    readonly property int keepFor: 5 * 60 * 1000
    property double closedAt: 0
    property bool resumed: false
    /** What was typed but not sent, or sent and cut off by closing. */
    property string draft: ""

    /** The picture is there to be translated, and gone again once the surface closes. */
    property bool translating: false
    /** A language asked for just this once. */
    property string languageOnce: ""
    readonly property string language: languageOnce || Flags.translateTo || Languages.forLocale(Qt.locale().name)
    /** Why there is nothing to translate. */
    property string lookError: ""

    /** Set while a picture is on its way: the surface closes for the screenshot and opens again with it. */
    property bool looking: false

    /** The answer was only "opened it": nothing left to read. */
    signal finished()

    function clear() {
        result = "";
        error = "";
        action = "";
        instruction = "";
        steps = [];
        confirm = "";
        picks = [];
        manual = "";
        why = "";
        launched = false;
    }

    function open() {
        stop();
        openedAt = Date.now();
        shown = true;
        older = "";
        // a new picture or newly highlighted text is a new subject
        resumed = !looking && openedAt - closedAt < keepFor && highlightedAt <= closedAt;
        if (!resumed) {
            const picture = looking ? image : "";
            const translate = looking && translating;
            startOver();
            image = picture;
            translating = translate;
        }
        looking = false;
        grabProc.running = true;
    }

    function close(typed) {
        const cut = busy;
        const unsent = typed.trim().length > 0 ? typed : cut && action === "custom" ? instruction : "";
        shown = false;
        stop();
        if (translating) {
            startOver();
            // not forget(): the next picture may already be on its way
            Quickshell.execDetached(["python3", script, "forget"]);
            return;
        }
        if (cut)
            clear();
        draft = unsent;
        closedAt = Date.now();
    }

    /** Forgets the conversation and what it was about. */
    function startOver() {
        stop();
        clear();
        source = "";
        image = "";
        address = "";
        draft = "";
        history = [];
        urls = [];
        seenPrivate = false;
        translating = false;
        languageOnce = "";
    }

    /** Also deletes the picture and what was handed to Claude. Not part of startOver(), which a new picture goes through too. */
    function forget() {
        lookProc.wanted = false;
        lookProc.running = false;
        startOver();
        Quickshell.execDetached(["python3", script, "forget"]);
    }

    /** Forgets the highlighted text or picture, for a plain question: a selection outlives the moment it was made. */
    function dropSource() {
        stop();
        clear();
        if (source.length > 0)
            older = source;
        source = "";
        image = "";
        highlightedAt = 0;
    }

    function useOlder() {
        stop();
        clear();
        source = older;
        older = "";
    }

    function stop() {
        confirm = "";
        picks = [];
        ended = true;
        runProc.running = false;
    }

    function nextModel() {
        const from = image.length > 0 ? vision : models;
        if (from.length > 1)
            Flags.aiModel = from[(from.indexOf(model) + 1) % from.length];
    }

    function start(act, text) {
        if (busy || loading || (source.length === 0 && act !== "custom" && !(translating && act === "translate" && image.length > 0)))
            return false;
        if (model.length === 0) {
            if (image.length > 0)
                error = translating ? "No model here can see pictures." : "No model here can see pictures. Ask Claude can.";
            return false;
        }
        clear();
        action = act;
        instruction = text || "";
        ended = false;
        runProc.agent = act === "custom";
        runProc.running = true;
        return true;
    }

    function again() {
        if (action.length > 0)
            start(action, instruction);
    }

    /** The yes or no to the command on screen. A yes right after it appeared was meant for something else. */
    function answer(ok) {
        if (confirm.length === 0 || (ok && Date.now() - confirmAt < 700))
            return;
        confirm = "";
        why = "";
        runProc.write(JSON.stringify({ ok: ok }) + "\n");
    }

    /** The one chosen from the list on screen; -1 for none of them. */
    function pick(n) {
        if (picks.length === 0 || n >= picks.length)
            return;
        picks = [];
        runProc.write(JSON.stringify({ pick: n }) + "\n");
    }

    /** Words instead of a choice, such as "the live one". */
    function pickByText(text) {
        picks = [];
        runProc.write(JSON.stringify({ text: text }) + "\n");
    }

    function copy() {
        Quickshell.clipboardText = result;
    }

    /** The surface must already be closing: the paste goes to whatever window has the keyboard. */
    function replace() {
        pasteProc.payload = JSON.stringify({ text: result, address: address });
        pasteProc.running = true;
    }

    /** Into another language than the usual one, this once. Starts by itself when the running one has stopped, see translateNow. */
    function translateInto(name) {
        stop();
        languageOnce = name;
        clear();
    }

    /** "region" for a part of the screen, "copied" for the picture on the clipboard, "translate" for a part to translate. */
    function look(what) {
        stop();
        lookProc.what = what;
        lookProc.wanted = true;
        lookProc.running = true;
    }

    /** Hands the question over to Claude Code in a terminal. Only ever called by the user's own click or key. */
    function askClaude(text) {
        claudeProc.payload = JSON.stringify({ instruction: text || instruction || (action.length > 0 ? action + " this text" : ""),
            text: source, image: image, answer: result });
        claudeProc.running = true;
    }

    function launch(id) {
        const entry = DesktopEntries.applications.values.find(e => e.id === id || e.id === id + ".desktop");
        if (!entry) {
            Quickshell.execDetached(["env", "-u", "MALLOC_CONF", "gtk-launch", id]);
            return;
        }
        const cmd = entry.runInTerminal ? [Quickshell.env("TERMINAL") || "ghostty", "-e"].concat(entry.command) : entry.command;
        Quickshell.execDetached(["bash", scripts + "launch-guard.sh", entry.name, entry.icon || "", entry.workingDirectory || ""].concat(cmd));
    }

    function receive(d) {
        if (d.step)
            steps = steps.concat([d.step]);
        if (d.t) {
            result += d.t;
        } else if (d.reset) {
            result = "";
        } else if (d.timer) {
            Countdown.start(d.timer.seconds, d.timer.label);
        } else if (d.launch) {
            launched = true;
            launch(d.launch);
        } else if (d.confirm) {
            why = d.why || "";
            confirmAt = Date.now();
            confirmTitle = d.title || "";
            confirmGo = d.go || "";
            confirm = d.confirm;
        } else if (d.pick) {
            picks = d.pick;
        } else if (d.manual) {
            why = d.why || "";
            manual = d.manual;
        } else if (d.error) {
            ended = true;
            confirm = "";
            error = d.error;
        } else if (d.done) {
            ended = true;
            result = result.trim();
            if (action === "custom") {
                history = history.concat([{ q: instruction, a: result }]).slice(-4);
                urls = d.urls || [];
                seenPrivate = d.private === true;
                if (launched && steps.length === 1)
                    finished();
            }
        }
    }

    /** The picture to translate is here, so is the list of models, and nothing was made of it yet. */
    readonly property bool translateNow: translating && shown && !loading && !busy && image.length > 0 && action.length === 0
    onTranslateNowChanged: if (translateNow) Qt.callLater(() => { if (root.translateNow) root.start("translate"); })

    Process {
        id: grabProc
        command: ["python3", root.script, "grab"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const d = JSON.parse(this.text);
                    const fresh = root.openedAt - root.highlightedAt < 60000;
                    if (!root.resumed)
                        root.source = fresh && root.image.length === 0 ? d.text : "";
                    root.older = root.source.length > 0 ? "" : d.text;
                    // text picked up again still belongs to the window it came from
                    if (!root.resumed || root.source.length === 0)
                        root.address = d.address;
                    root.models = d.models;
                    root.vision = d.vision;
                    root.imageCopied = d.image;
                    root.error = root.translating && root.lookError || d.error;
                } catch (e) {
                    root.error = "Couldn't read the highlighted text";
                }
            }
        }
    }

    /** Only notes the moment something was highlighted; the text itself is read when the surface opens. */
    Process {
        id: highlightWatch
        property double since: 0
        running: Flags.askAi
        command: ["wl-paste", "--primary", "--watch", "sh", "-c", "cat >/dev/null; echo"]
        onStarted: since = Date.now()
        onExited: if (Flags.askAi) watchAgain.restart()
        stdout: SplitParser {
            // the first line is about what was highlighted before the pill started
            onRead: {
                if (!root.shown && Date.now() - highlightWatch.since > 1000)
                    root.highlightedAt = Date.now();
            }
        }
    }

    /** Set by hand as well: restarting the watch replaced its binding. */
    Connections {
        target: Flags
        function onAskAiChanged() {
            highlightWatch.running = Flags.askAi;
            if (!Flags.askAi)
                root.forget();
        }
    }

    Timer {
        id: watchAgain
        interval: 5000
        onTriggered: highlightWatch.running = Flags.askAi
    }

    Process {
        id: runProc
        property bool agent: false
        stdinEnabled: true
        command: agent ? ["python3", root.scripts + "askagent.py", "run"] : ["python3", root.script, "run"]
        onStarted: write(JSON.stringify({ action: root.action, instruction: root.instruction, text: root.source, model: root.model, language: root.language,
            image: root.image, history: root.history, urls: root.urls, private: root.seenPrivate }) + "\n")
        onExited: {
            root.confirm = "";
            root.picks = [];
            if (!root.ended)
                root.error = "Something went wrong and there is no answer. Try again.";
        }
        stdout: SplitParser {
            onRead: (line) => {
                let d = null;
                try {
                    d = JSON.parse(line);
                } catch (e) {
                    return;
                }
                root.receive(d);
            }
        }
    }

    Process {
        id: lookProc
        property string what: "region"
        /** Off once it was called back, though it may still say where its picture is. */
        property bool wanted: false
        command: ["python3", root.script, "look", what]
        stdout: StdioCollector {
            onStreamFinished: {
                if (!lookProc.wanted)
                    return;
                const said = this.text.trim();
                const path = said[0] === "!" ? "" : said;
                root.lookError = said[0] === "!" ? said.substring(1) : "";
                if (lookProc.what === "translate") {
                    if (said.length === 0)
                        return;
                    root.startOver();
                    root.image = path;
                    root.imageRev++;
                    root.translating = true;
                    root.looking = true;
                    Quickshell.execDetached([root.scripts + "open-surface.sh", "askai"]);
                    return;
                }
                if (path.length > 0) {
                    root.source = "";
                    root.clear();
                    root.image = path;
                    root.imageRev++;
                }
                if (lookProc.what === "region") {
                    root.looking = path.length > 0;
                    Quickshell.execDetached([root.scripts + "open-surface.sh", "askai"]);
                }
            }
        }
    }

    Process {
        id: claudeProc
        property string payload: ""
        stdinEnabled: true
        command: ["python3", root.scripts + "askagent.py", "claude"]
        onStarted: write(payload + "\n")
    }

    Process {
        id: pasteProc
        property string payload: ""
        stdinEnabled: true
        command: ["python3", root.script, "paste"]
        onStarted: write(payload + "\n")
    }
}
