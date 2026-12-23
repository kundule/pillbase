pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

/**
 * State behind the Ask AI surface: the text that was highlighted when it opened, and the answer as it streams in
 * from textai.py. Closing the surface stops the model.
 */
Singleton {
    id: root

    readonly property string script: Quickshell.env("HOME") + "/.config/hypr/scripts/textai.py"

    property string source: ""
    property string address: ""
    property var models: []
    property string result: ""
    property string error: ""
    /** Key of the action that is running or produced the result; "custom" for a typed instruction. */
    property string action: ""
    property string instruction: ""
    readonly property bool busy: runProc.running
    readonly property bool loading: grabProc.running
    readonly property string model: models.indexOf(Flags.aiModel) >= 0 ? Flags.aiModel : (models[0] || "")

    function open() {
        stop();
        source = "";
        address = "";
        result = "";
        error = "";
        action = "";
        instruction = "";
        grabProc.running = true;
    }

    /** Forgets the highlighted text, for a plain question: a selection outlives the moment it was made. */
    function dropSource() {
        stop();
        source = "";
        result = "";
        action = "";
    }

    function stop() {
        runProc.running = false;
    }

    function nextModel() {
        if (models.length > 1)
            Flags.aiModel = models[(models.indexOf(model) + 1) % models.length];
    }

    function start(act, text) {
        if (busy || loading || model.length === 0 || (source.length === 0 && act !== "custom"))
            return;
        action = act;
        instruction = text || "";
        result = "";
        error = "";
        runProc.running = true;
    }

    function again() {
        if (action.length > 0)
            start(action, instruction);
    }

    function copy() {
        Quickshell.clipboardText = result;
    }

    /** The surface must already be closing: the paste goes to whatever window has the keyboard. */
    function replace() {
        pasteProc.payload = JSON.stringify({ text: result, address: address });
        pasteProc.running = true;
    }

    Process {
        id: grabProc
        command: ["python3", root.script, "grab"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const d = JSON.parse(this.text);
                    root.source = d.text;
                    root.address = d.address;
                    root.models = d.models;
                    root.error = d.error;
                } catch (e) {
                    root.error = "Couldn't read the highlighted text";
                }
            }
        }
    }

    Process {
        id: runProc
        stdinEnabled: true
        command: ["python3", root.script, "run"]
        onStarted: write(JSON.stringify({ action: root.action, instruction: root.instruction, text: root.source, model: root.model }) + "\n")
        stdout: SplitParser {
            onRead: (line) => {
                try {
                    const d = JSON.parse(line);
                    if (d.t)
                        root.result += d.t;
                    else if (d.error)
                        root.error = d.error;
                    else if (d.done)
                        root.result = root.result.trim();
                } catch (e) {}
            }
        }
    }

    Process {
        id: pasteProc
        property string payload: ""
        stdinEnabled: true
        command: ["python3", root.script, "paste"]
        onStarted: write(payload + "\n")
    }
}
