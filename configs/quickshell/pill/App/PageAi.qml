import QtQuick
import "../Singletons"
import "app.js" as App
import "../lib/languages.js" as Languages

/** Which AI features run. The switch on top is only both others at once, so there is no hidden third state. */
AppPage {
    id: page
    pageId: "ai"
    resettable: false

    readonly property bool any: Flags.askAi || Flags.dictateEnabled

    function setAll(on) {
        Flags.askAi = on;
        Flags.dictateEnabled = on && Dictate.installed;
    }

    Component.onCompleted: Dictate.recheck()

    AppGroup {
        title: "AI"
        hint: "The models run on this computer. Only web searches and Ask Claude go online, and only when you use them"

        AppRow {
            label: "AI features"
            sub: page.any ? "Turn off if you don't need them, or if this computer is short on memory"
                : "All off: the pill loads no models. Ollama is a separate program and stays as it is"
            key: "ai.all"
            clickable: true
            onClicked: page.setAll(!page.any)
            AppToggle {
                checked: page.any
                onToggled: on => page.setAll(on)
            }
        }
    }

    AppGroup {
        title: "Features"

        AppRow {
            label: "Ask AI"
            sub: "Super+R: ask about highlighted text or the screen, open programs, find files, play music. Needs Ollama and a model. Ask Claude sends the question, with its text or picture, to Anthropic, and Claude Code keeps the chat on this computer, for 30 days by default"
            key: "ai.ask"
            clickable: true
            onClicked: Flags.askAi = !Flags.askAi
            AppToggle {
                checked: Flags.askAi
                onToggled: on => Flags.askAi = on
            }
        }

        AppRow {
            label: "Translate into"
            sub: "Super+Shift+T picks an area of the screen and translates its text. Needs a model that can see, such as gemma4"
            key: "ai.translate"
            enabled: Flags.askAi
            opacity: enabled ? 1 : 0.5
            AppSelect {
                minWidth: 240
                options: Languages.options(Qt.locale().name)
                value: Flags.translateTo
                onPicked: v => Flags.translateTo = v
            }
        }

        AppRow {
            label: "Dictation"
            sub: Dictate.setupRunning ? "Setting up…"
                : Dictate.installed ? "Hold " + Dictate.keyLabel + " and talk, and the words land where you type"
                : "Not set up yet: it needs about 2 GB of speech models"
            key: "ai.dictation"

            Row {
                spacing: 12 * page.s

                AppButton {
                    small: true
                    anchors.verticalCenter: parent.verticalCenter
                    text: Dictate.installed ? "Options" : "Set up"
                    onClicked: App.open("dictation")
                }
                AppToggle {
                    visible: Dictate.installed
                    anchors.verticalCenter: parent.verticalCenter
                    checked: Flags.dictateEnabled
                    onToggled: on => Flags.dictateEnabled = on
                }
            }
        }
    }
}
