#!/usr/bin/env bash
#
# Self-check for the lock's password step: the real Auth.qml against a stand-in PAM
# service whose answer depends on the password typed. A check that hangs must be given
# up, must not unlock later, and must leave the next try working.
# Nothing here touches the real session, its lock or the user's password.

set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
command -v quickshell >/dev/null || { echo "skipped, no quickshell"; exit 0; }
[ -e /usr/lib/security/pam_exec.so ] || [ -e /usr/lib64/security/pam_exec.so ] || { echo "skipped, no pam_exec"; exit 0; }
t="$(mktemp -d)"
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/pam" "$t/run" "$t/home"
chmod 700 "$t/run"

cat >"$t/check" <<'EOS'
#!/bin/sh
pw=$(tr -d '\000')
case "$pw" in
    good) exit 0 ;;
    hang) sleep 3; exit 0 ;;
    *) exit 1 ;;
esac
EOS
chmod +x "$t/check"
echo "auth required pam_exec.so quiet expose_authtok $t/check" >"$t/pam/login"

sed -e "s|config: \"login\"|config: \"login\"; configDirectory: \"$t/pam\"|" -e 's/interval: 40000/interval: 1000/' \
    "$here/../../quickshell/lock/Auth.qml" >"$t/Auth.qml"
grep -q "$t/pam" "$t/Auth.qml"
grep -q 'interval: 1000' "$t/Auth.qml"

cat >"$t/shell.qml" <<'EOF2'
import QtQuick
import Quickshell

ShellRoot {
    id: root
    property var tries: ["bad", "hang", "good"]
    property int n: 0
    function next() { auth.submit(tries[n]); }
    function said(what) {
        // Quickshell reports a PAM error twice, as an error and as a completed check
        if (wait.running)
            return;
        console.log("RESULT " + tries[n] + " " + what + " active=" + auth.authenticating + " msg=" + auth.lastError);
        n++;
        // after the hang, wait past the moment its late "yes" would have come
        if (n < tries.length) { wait.interval = tries[n - 1] === "hang" ? 3000 : 50; wait.start(); }
        else Qt.exit(0);
    }
    Timer { id: wait; onTriggered: root.next() }
    Auth {
        id: auth
        user: Quickshell.env("USER")
        onFailed: root.said("failed")
        onSucceeded: root.said("succeeded")
    }
    Component.onCompleted: next()
}
EOF2

env -u WAYLAND_DISPLAY -u DISPLAY -u HYPRLAND_INSTANCE_SIGNATURE USER="$(id -un)" \
    HOME="$t/home" XDG_RUNTIME_DIR="$t/run" XDG_CONFIG_HOME="$t/home/.config" XDG_STATE_HOME="$t/home/.local/state" \
    XDG_CACHE_HOME="$t/home/.cache" DBUS_SESSION_BUS_ADDRESS="unix:path=$t/no-bus" QT_QPA_PLATFORM=offscreen \
    timeout 20 quickshell -p "$t" --no-color >"$t/log" 2>&1 || true

got="$(grep -o 'RESULT.*' "$t/log" || true)"
want="RESULT bad failed active=false msg=
RESULT hang failed active=false msg=no answer, try again
RESULT good succeeded active=false msg="
[ "$got" = "$want" ] || { echo "FAIL, got:" >&2; echo "$got" >&2; tail -n 20 "$t/log" >&2; exit 1; }
echo ok
