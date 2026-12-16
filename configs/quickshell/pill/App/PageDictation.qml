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
                    onClicked: Quickshell.execDetached(["xdg-open", Dictate.setupLog])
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
        title: "Dictation"
        visible: Dictate.installed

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
        title: "Words"
        visible: Dictate.installed && Dictate.takes > 0

        AppRow {
            label: Dictate.todayWords + " today · " + Dictate.totalWords + " in all"
            sub: Dictate.takes + " takes, about " + Dictate.minutesSaved + " min of typing saved"
            key: "dictation.stats"
        }
    }

    AppGroup {
        title: "History"
        hint: "Newest first. Copy puts a take back on the clipboard"
        visible: Dictate.installed && Dictate.history.length > 0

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
}
