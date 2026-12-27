import QtQuick
import Quickshell
import Quickshell.Io
import "Singletons"

/**
 * Gives the screenshot just taken a name of its own; shot.sh does the renaming, so its rules hold for the command line too.
 */
PillSurface {
    id: root

    mTop: Theme.inset.top
    mLeft: Theme.inset.side
    mRight: Theme.inset.side
    mBottom: Theme.inset.bottom

    implicitHeight: col.implicitHeight

    readonly property string path: ScreenRec.renamePath
    property string error: ""

    holdsFocus: field.input.activeFocus

    function begin() {
        error = "";
        field.text = path.substring(path.lastIndexOf("/") + 1).replace(/\.png$/i, "");
        Qt.callLater(() => {
            field.input.forceActiveFocus();
            field.input.selectAll();
        });
    }

    onOpenChanged: if (open) begin()
    onPathChanged: if (open) begin()

    function save() {
        if (renamer.running || path.length === 0)
            return;
        error = "";
        renamer.command = [Quickshell.env("HOME") + "/.config/hypr/scripts/shot.sh", "act", "rename", path, field.text];
        renamer.running = true;
    }

    Process {
        id: renamer
        stderr: StdioCollector { id: said }
        onExited: (code) => {
            if (code === 0)
                root.requestClose();
            else
                root.error = said.text.trim() || "The file couldn't be renamed";
        }
    }

    Column {
        id: col
        width: root.width
        spacing: Theme.sp.m * root.s

        SurfaceHeader {
            s: root.s
            glyph: "名"
            title: "Rename screenshot"
        }

        SearchField {
            id: field
            width: parent.width
            s: root.s
            placeholder: "Name"
            restOpacity: 0.4
            showCursor: true
            catchEscape: false
            onAccepted: root.save()
        }

        Item {
            width: parent.width
            height: saveBtn.height

            Text {
                anchors.left: parent.left
                anchors.right: saveBtn.left
                anchors.rightMargin: Theme.sp.s * root.s
                anchors.verticalCenter: parent.verticalCenter
                text: root.error
                textFormat: Text.PlainText
                color: Theme.danger
                font.family: Theme.font
                font.pixelSize: Theme.fs.meta * root.s
                elide: Text.ElideRight
            }

            Button {
                id: saveBtn
                anchors.right: parent.right
                s: root.s
                text: "Rename"
                kind: "primary"
                enabled: field.text.trim().length > 0 && !renamer.running
                onClicked: root.save()
            }
        }
    }
}
