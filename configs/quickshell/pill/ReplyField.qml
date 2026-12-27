import QtQuick
import "Singletons"

/**
 * Answers a notification: Enter sends, Escape leaves and keeps what was typed for next time.
 */
SearchField {
    id: field

    property var notif: null
    signal gaveUp()

    fontSize: Theme.fs.body
    showCursor: true
    restOpacity: 0.7
    placeholder: notif ? (notif.hints["x-kde-reply-placeholder-text"] || notif.inlineReplyPlaceholder || "Reply") : ""

    onTextChanged: if (notif) Notifs.drafts[notif.id] = text
    onAccepted: Notifs.sendReply(notif, text)
    onDismissed: gaveUp()

    Component.onCompleted: {
        text = (notif && Notifs.drafts[notif.id]) || "";
        input.cursorPosition = text.length;
        input.forceActiveFocus();
    }

    Button {
        anchors.verticalCenter: parent.verticalCenter
        s: field.s
        kind: "primary"
        enabled: field.text.trim().length > 0
        text: "Send"
        onClicked: Notifs.sendReply(field.notif, field.text)
    }
}
