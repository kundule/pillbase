pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io

/**
 * Closes live wallpapers while a game is open, if WallEngine "closeForGames" says so: a paused one (WallCover) still holds
 * its graphics memory. A marker file tells wallpaper.sh, so a wallpaper picked meanwhile doesn't start the engine either.
 * The still picture stays up. Once the last game is closed, what belongs on each screen starts again.
 */
Singleton {
    id: root

    /** Reading this from the shell creates the singleton, which is lazy otherwise. */
    readonly property bool watching: true
    readonly property string marker: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/pillbase-wallpaper-game"
    readonly property bool playing: WallEngine.closeForGames
        && Hyprland.toplevels.values.some(t => GameModels.isGame(t.lastIpcObject))

    onPlayingChanged: settle.restart()
    /** The pill may have been restarted during a game, or after one: the marker is put right in either case. */
    Component.onCompleted: settle.restart()

    /** Between a launcher's window and the game's there may be none for a while; the wallpaper isn't worth starting then. */
    Timer {
        id: settle
        interval: root.playing || !WallEngine.closeForGames ? 1000 : 8000
        onTriggered: apply.running ? apply.again = true : apply.running = true
    }

    /** Does nothing when the marker already says so. */
    Process {
        id: apply
        property bool again: false
        command: ["sh", "-c", 'if [ "$1" = true ]; then [ -e "$2" ] && exit; : > "$2"; else [ -e "$2" ] || exit; rm -f "$2"; fi; exec "$3" media',
            "sh", String(root.playing), root.marker, WallEngine.setScript]
        onExited: {
            if (again) {
                again = false;
                running = true;
            }
        }
    }
}
