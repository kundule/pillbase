#!/bin/sh
# Live monitor change with a dead-man revert, driven by the pill's Display page.
#   apply  OUT NEW_SPEC OLD_SPEC   eval NEW_SPEC now; eval OLD_SPEC after 14 s unless kept.
#                                  Refused: OLD_SPEC goes back at once, exit 3 (4 if that fails too)
#   keep   OUT                     cancel the pending revert
#   revert OUT                     put OLD_SPEC back now
# Specs are whole `hl.monitor({ ... })` calls, so a revert restores every field
# (rotation, bit depth, colour mode...), not just mode/position/scale.
verb=$1
out=$2

old_file="${XDG_RUNTIME_DIR:-/tmp}/pillbase-display-$out.old"
pending_file="${XDG_RUNTIME_DIR:-/tmp}/pillbase-display-$out.pending"

run() {
    hyprctl eval "$1 return \"ok\"" >/dev/null 2>&1
}

case "$verb" in
apply)
    new_spec=$3
    old_spec=$4
    [ -n "$new_spec" ] && [ -n "$old_spec" ] || exit 2
    # A second apply before keep/revert still reverts to the first, truly old, state.
    [ -e "$old_file" ] || printf '%s' "$old_spec" > "$old_file" || exit 1
    known_good=$(cat "$old_file")
    token=$(date +%s%N)
    printf '%s' "$token" > "$pending_file"
    if ! run "$new_spec"; then
        # The new token already stopped any earlier timer, so nothing else would put this back.
        code=3
        run "$known_good" || code=4
        rm -f "$pending_file" "$old_file"
        exit "$code"
    fi
    setsid -f sh -c '
        pending=$1
        old=$2
        token=$3
        sleep 14
        if [ "$(cat "$pending" 2>/dev/null)" = "$token" ]; then
            hyprctl eval "$(cat "$old") return \"ok\"" >/dev/null 2>&1
            rm -f "$pending" "$old"
        fi
    ' sh "$pending_file" "$old_file" "$token" >/dev/null 2>&1
    ;;
keep)
    rm -f "$pending_file" "$old_file"
    ;;
revert)
    if [ -e "$old_file" ]; then
        run "$(cat "$old_file")"
    fi
    rm -f "$pending_file" "$old_file"
    ;;
*)
    exit 2
    ;;
esac
