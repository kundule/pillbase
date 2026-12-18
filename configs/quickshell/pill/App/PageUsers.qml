pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Widgets
import "../Singletons"
import "app.js" as App

/**
 * Accounts on this computer, through AccountsService (scripts/users.py): your picture, name and
 * password, other people's account type, and adding or removing accounts. Changes that need an
 * administrator bring up the polkit password prompt.
 */
AppPage {
    id: page
    pageId: "users"
    resettable: false

    readonly property string helper: Quickshell.env("HOME") + "/.config/hypr/scripts/users.py"

    property var users: []
    property bool loaded: false
    readonly property var me: users.find(u => u.me) || null
    readonly property var others: users.filter(u => !u.me)

    /** Bumped after a picture change so the Image reloads the same path. */
    property int iconRev: 0
    property bool busy: false
    property int confirmUid: -1
    property bool changingPw: false

    function iconUrl(u) {
        return u && u.icon ? "file://" + u.icon + "?v=" + page.iconRev : "";
    }

    function displayName(u) {
        return u ? (u.realName.length > 0 ? u.realName : u.userName) : "";
    }

    function refresh() {
        listProc.running = false;
        listProc.running = true;
    }

    /** One change at a time: `okMsg` toasts on success, the helper's error otherwise. */
    function run(args, okMsg, password, after) {
        if (page.busy)
            return;
        page.busy = true;
        job.okMsg = okMsg;
        job.after = after || null;
        job.environment = { USERS_PASSWORD: password || null };
        job.command = ["python3", page.helper].concat(args);
        job.running = true;
    }

    function pickPicture() {
        if (!page.me || page.busy)
            return;
        picker.running = true;
    }

    Component.onCompleted: refresh()

    Process {
        id: listProc
        command: ["python3", page.helper, "list"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const r = JSON.parse(this.text);
                    if (r.ok)
                        page.users = r.users;
                    else
                        App.toast(r.error, "error");
                } catch (e) {
                    App.toast("Couldn't read the user list", "error");
                }
                page.loaded = true;
            }
        }
    }

    Process {
        id: job
        property string okMsg: ""
        property var after: null
        stdout: StdioCollector {
            onStreamFinished: {
                let r = null;
                try {
                    r = JSON.parse(this.text);
                } catch (e) {}
                page.busy = false;
                if (r && r.ok) {
                    if (job.okMsg.length > 0)
                        App.toast(job.okMsg);
                    if (job.after)
                        job.after();
                } else {
                    App.toast(r ? r.error : "That didn't work", "error");
                }
                page.refresh();
            }
        }
    }

    /** kdialog where it's installed, zenity otherwise; prints the chosen path. */
    Process {
        id: picker
        command: ["sh", "-c", "if command -v kdialog >/dev/null 2>&1; then kdialog --getopenfilename \"$HOME\" 'Images (*.png *.jpg *.jpeg *.webp *.gif *.bmp)'; "
            + "else zenity --file-selection --file-filter='Images | *.png *.jpg *.jpeg *.webp *.gif *.bmp'; fi"]
        stdout: StdioCollector {
            onStreamFinished: {
                const path = this.text.trim();
                if (path.length > 0 && page.me)
                    page.run(["set-icon", String(page.me.uid), path], "Picture changed", "", () => page.iconRev++);
            }
        }
    }

    component Avatar: ClippingRectangle {
        id: av
        property var user: null
        property real size: 40
        width: size * page.s
        height: size * page.s
        radius: width / 2
        color: Theme.tileBg
        border.width: 1
        border.color: Theme.border

        Image {
            id: avImg
            anchors.fill: parent
            source: page.iconUrl(av.user)
            sourceSize: Qt.size(Math.ceil(av.width * 2), Math.ceil(av.height * 2))
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            cache: false
            visible: status === Image.Ready
        }
        Text {
            anchors.centerIn: parent
            visible: avImg.status !== Image.Ready
            text: page.displayName(av.user).charAt(0).toUpperCase()
            color: Theme.cream
            font.family: Theme.font
            font.pixelSize: av.height * 0.42
            font.weight: Font.DemiBold
        }
    }

    AppGroup {
        title: "Your account"
        hint: page.me ? page.me.userName + (page.me.admin ? " · administrator" : "") : (page.loaded ? "" : "Loading…")

        AppRow {
            label: "Picture"
            sub: "Shown on the login screen. Click it to choose an image; it's cropped to a square"
            key: "users.picture"
            clickable: true
            onClicked: page.pickPicture()

            Avatar {
                user: page.me
                size: 56
                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: page.pickPicture()
                }
            }
        }

        AppRow {
            label: "Name"
            sub: "Your full name, shown on the login screen. The username " + (page.me ? "(" + page.me.userName + ") " : "") + "stays the same"
            key: "users.name"
            AppField {
                id: nameField
                fieldWidth: 240
                text: page.me ? page.me.realName : ""
                placeholder: "Your name"
                onAccepted: (t) => {
                    if (page.me && t.trim() !== page.me.realName)
                        page.run(["set-name", String(page.me.uid), t.trim()], "Name changed");
                }
            }
        }

        AppRow {
            label: "Password"
            sub: page.changingPw ? "Type it twice. Saving asks for your current password" : "The one you sign in, unlock and use sudo with"
            key: "users.password"
            visible: !page.changingPw
            AppButton {
                small: true
                text: "Change…"
                onClicked: {
                    page.changingPw = true;
                    pwNew.text = "";
                    pwAgain.text = "";
                    pwNew.input.forceActiveFocus();
                }
            }
        }

        AppRow {
            label: "New password"
            visible: page.changingPw
            AppField {
                id: pwNew
                fieldWidth: 240
                placeholder: "New password"
                Component.onCompleted: input.echoMode = TextInput.Password
            }
        }

        AppRow {
            label: "Again"
            sub: pwAgain.text.length > 0 && pwAgain.text !== pwNew.text ? "These don't match yet" : ""
            visible: page.changingPw
            AppField {
                id: pwAgain
                fieldWidth: 240
                placeholder: "Same again"
                valid: pwAgain.text.length === 0 || pwAgain.text === pwNew.text
                Component.onCompleted: input.echoMode = TextInput.Password
            }
        }

        AppRow {
            visible: page.changingPw
            Row {
                spacing: 8 * page.s
                AppButton {
                    small: true
                    kind: "ghost"
                    text: "Cancel"
                    onClicked: page.changingPw = false
                }
                AppButton {
                    small: true
                    kind: "primary"
                    text: "Save password"
                    enabled: pwNew.text.length > 0 && pwNew.text === pwAgain.text && !page.busy
                    onClicked: page.run(["set-password", String(page.me.uid)], "Password changed", pwNew.text, () => {
                        page.changingPw = false;
                        pwNew.text = "";
                        pwAgain.text = "";
                    })
                }
            }
        }
    }

    AppGroup {
        title: "Other users"
        hint: page.others.length === 0 ? "Nobody else has an account here yet" : "Administrators can install software and change other accounts"

        Repeater {
            model: page.others

            AppRow {
                id: other
                required property var modelData
                label: page.displayName(modelData)
                sub: page.confirmUid === modelData.uid
                    ? "Remove " + modelData.userName + "? Keeping their files leaves /home/" + modelData.userName + " in place"
                    : modelData.userName + (modelData.noPassword ? " · no password" : "") + (modelData.locked ? " · locked" : "")
                key: "users.user." + modelData.userName

                Row {
                    spacing: 8 * page.s
                    visible: page.confirmUid !== other.modelData.uid

                    Avatar {
                        user: other.modelData
                        size: 30
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    AppSeg {
                        s: page.s
                        anchors.verticalCenter: parent.verticalCenter
                        options: [{ label: "Standard", value: "standard" }, { label: "Administrator", value: "admin" }]
                        value: other.modelData.admin ? "admin" : "standard"
                        onPicked: (v) => {
                            if ((v === "admin") !== other.modelData.admin)
                                page.run(["set-type", String(other.modelData.uid), v], other.modelData.userName + " is now " + (v === "admin" ? "an administrator" : "a standard user"));
                        }
                    }
                    AppButton {
                        small: true
                        kind: "danger"
                        icon: "trash"
                        text: "Remove"
                        anchors.verticalCenter: parent.verticalCenter
                        onClicked: page.confirmUid = other.modelData.uid
                    }
                }

                Row {
                    spacing: 8 * page.s
                    visible: page.confirmUid === other.modelData.uid
                    AppButton {
                        small: true
                        kind: "ghost"
                        text: "Cancel"
                        onClicked: page.confirmUid = -1
                    }
                    AppButton {
                        small: true
                        text: "Remove, keep files"
                        onClicked: page.run(["delete", String(other.modelData.uid), "keep"], other.modelData.userName + " removed", "", () => page.confirmUid = -1)
                    }
                    AppButton {
                        small: true
                        kind: "danger"
                        text: "Remove with files"
                        onClicked: page.run(["delete", String(other.modelData.uid), "remove"], other.modelData.userName + " and their files removed", "", () => page.confirmUid = -1)
                    }
                }
            }
        }
    }

    AppGroup {
        title: "Add a user"
        hint: "Asks for an administrator password"

        AppRow {
            label: "Full name"
            key: "users.add.name"
            AppField {
                id: newName
                fieldWidth: 240
                placeholder: "Alex Smith"
                onEdited: (t) => {
                    if (!newUser.touched)
                        newUser.text = t.toLowerCase().replace(/[^a-z0-9_-]/g, "").replace(/^[^a-z_]+/, "").slice(0, 32);
                }
            }
        }
        AppRow {
            label: "Username"
            sub: newUser.text.length > 0 && !newUser.ok ? "Lowercase letters, digits, - and _, starting with a letter"
                : page.users.some(u => u.userName === newUser.text) ? "That username is taken"
                : "What they sign in with. Can't be changed later"
            key: "users.add.username"
            AppField {
                id: newUser
                property bool touched: false
                readonly property bool ok: /^[a-z_][a-z0-9_-]{0,31}$/.test(text) && !page.users.some(u => u.userName === text)
                fieldWidth: 240
                mono: true
                placeholder: "alex"
                valid: text.length === 0 || ok
                onEdited: touched = true
            }
        }
        AppRow {
            label: "Password"
            sub: "Leave empty to set it later"
            key: "users.add.password"
            AppField {
                id: newPw
                fieldWidth: 240
                placeholder: "Password"
                Component.onCompleted: input.echoMode = TextInput.Password
            }
        }
        AppRow {
            label: "Account type"
            key: "users.add.type"
            AppSeg {
                id: newType
                s: page.s
                property string pick: "standard"
                options: [{ label: "Standard", value: "standard" }, { label: "Administrator", value: "admin" }]
                value: pick
                onPicked: (v) => pick = v
            }
        }
        AppRow {
            AppButton {
                kind: "primary"
                icon: "user-plus"
                text: "Add user"
                enabled: newUser.ok && !page.busy
                onClicked: page.run(["create", newUser.text, newName.text.trim(), newType.pick], newUser.text + " added", newPw.text, () => {
                    newName.text = "";
                    newUser.text = "";
                    newUser.touched = false;
                    newPw.text = "";
                    newType.pick = "standard";
                })
            }
        }
    }
}
