#!/usr/bin/env bash
#
# Self-check for display-apply.sh: a fake hyprctl on PATH logs every eval and refuses the
# specs named BAD. A refused change must go back at once and leave no timer or files behind;
# keep, revert and the 14 s timer must work as before. The cases run side by side (about 18 s).
# Nothing here touches the real monitors. Another copy of the script can be given as $1.

set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
script="${1:-$here/display-apply.sh}"
t="$(mktemp -d)"
trap 'rm -rf "$t"' EXIT
mkdir "$t/bin"
cat >"$t/bin/hyprctl" <<'EOF'
#!/bin/sh
[ "$1" = eval ] || exit 9
spec=${2% return \"ok\"}
printf '%s\n' "$spec" >>"$XDG_RUNTIME_DIR/evals"
case "$spec" in BAD*) exit 7 ;; esac
EOF
chmod +x "$t/bin/hyprctl"
export PATH="$t/bin:$PATH"
unset HYPRLAND_INSTANCE_SIGNATURE

# <verb> [specs], leaves the exit status in $code
helper() { code=0; sh "$script" "$1" DP-9 "${@:2}" || code=$?; }
exits() { [ "$code" = "$1" ] || { echo "exit $code, wanted $1"; return 1; }; }
evals() {
    local got
    got="$(paste -sd ' ' "$XDG_RUNTIME_DIR/evals")"
    [ "$got" = "$*" ] || { echo "evals: $got, wanted: $*"; return 1; }
}
files() {
    local got
    got="$(find "$XDG_RUNTIME_DIR" -name 'pillbase-display-*' | wc -l)"
    [ "$got" = "$1" ] || { echo "$got state files, wanted $1"; return 1; }
}

refused() {
    helper apply BAD OLD
    exits 3; evals BAD OLD; files 0
    sleep 16
    evals BAD OLD; files 0
}
# The second apply is given what runs now (NEW), but the last kept state is OLD.
refused_after_unkept() {
    helper apply NEW OLD
    exits 0; files 2
    sleep 2
    helper apply BAD NEW
    exits 3; evals NEW BAD OLD; files 0
    sleep 14
    evals NEW BAD OLD; files 0
}
refused_twice() {
    helper apply BAD BAD_OLD
    exits 4; evals BAD BAD_OLD; files 0
}
kept() {
    helper apply NEW OLD
    exits 0; evals NEW; files 2
    helper keep
    exits 0; files 0
    sleep 16
    evals NEW; files 0
}
reverted() {
    helper apply NEW OLD
    exits 0; evals NEW; files 2
    helper revert
    exits 0; evals NEW OLD; files 0
    sleep 16
    evals NEW OLD; files 0
}
timed_out() {
    helper apply NEW OLD
    exits 0
    sleep 12
    evals NEW; files 2
    sleep 4
    evals NEW OLD; files 0
}

cases=(refused refused_after_unkept refused_twice kept reverted timed_out)
pids=()
for c in "${cases[@]}"; do
    mkdir "$t/$c"
    (export XDG_RUNTIME_DIR="$t/$c"; "$c") >"$t/$c.log" 2>&1 &
    pids+=($!)
done
bad=0
for i in "${!cases[@]}"; do
    wait "${pids[$i]}" || { echo "FAIL ${cases[$i]}: $(cat "$t/${cases[$i]}.log")" >&2; bad=1; }
done
# A failed case stops early; let its timers end while the fake hyprctl is still there.
[ "$bad" = 0 ] || { sleep 15; exit 1; }
echo ok
