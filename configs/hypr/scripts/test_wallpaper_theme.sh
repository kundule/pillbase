#!/usr/bin/env bash
#
# Self-check: the colours come from the main screen's wallpaper alone. Runs wallpaper.sh itself with a home of its own;
# stand-ins for Hyprland and awww, and one for wallcolors.py's python3 that writes down which picture it gets.

set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/home" "$tmp/run" "$tmp/state/pillbase"
export HOME="$tmp/home" XDG_RUNTIME_DIR="$tmp/run" XDG_STATE_HOME="$tmp/state" XDG_CACHE_HOME="$tmp/cache" XDG_CONFIG_HOME="$tmp/home/.config" SCREENS="$tmp/screens" ASKED="$tmp/asked"
stand_in() { printf '#!/bin/sh\n%s\n' "$2" >"$tmp/bin/$1"; chmod +x "$tmp/bin/$1"; }
# shellcheck disable=SC2016
stand_in hyprctl 'cat "$SCREENS"'
# shellcheck disable=SC2016
stand_in python3 'for a; do :; done; echo "$a" >>"$ASKED"'
for f in awww awww-daemon busctl notify-send pkill mpvpaper; do stand_in "$f" 'exit 0'; done
stand_in pgrep 'exit 1'
export PATH="$tmp/bin:$PATH"
for n in 1 2 3 4; do : >"$tmp/$n.png"; done

# screens <focused> <name...>
screens() { local f=$1; shift; printf '%s\n' "$@" | jq -R . | jq -s --arg f "$f" 'map({name: ., focused: (. == $f)})' >"$SCREENS"; }
main() { echo "{\"soundMain\": \"$1\"}" >"$tmp/state/pillbase/wallpaper-engine.json"; }
# coloured <arguments>: the pictures the colours were made from
coloured() { : >"$ASKED"; bash "$here/wallpaper.sh" "$@"; sed "s#$tmp/##" "$ASKED" | tr '\n' ' '; }
is() { [ "$1" = "$2" ] || { echo "line ${BASH_LINENO[0]}: got '$1', wanted '$2'" >&2; exit 1; }; }

# nothing chosen: DP-1, though the other screen has the focus
screens HDMI-A-2 HDMI-A-2 DP-1
is "$(coloured set "$tmp/1.png")" "1.png "
is "$(coloured set "$tmp/2.png" HDMI-A-2)" ""
is "$(coloured set "$tmp/3.png" DP-1)" "3.png "
is "$(cat "$tmp/state/pillbase-wallpaper")" "$tmp/3.png"
is "$(coloured palette)" ""
# another main screen: its picture at once, and once
main HDMI-A-2
is "$(coloured palette)" "2.png "
is "$(coloured palette)" ""
is "$(coloured set "$tmp/4.png" DP-1)" ""
# the chosen one is unplugged: DP-1 stands in, and without that the first by name
screens DP-1 DP-1 DP-3
is "$(coloured set "$tmp/1.png" DP-1)" "1.png "
screens HDMI-A-3 HDMI-A-3 DP-3
is "$(coloured set "$tmp/2.png" HDMI-A-3)" ""
is "$(coloured set "$tmp/3.png" DP-3)" "3.png "
# one screen
screens eDP-1 eDP-1
is "$(coloured set "$tmp/4.png" eDP-1)" "4.png "
echo ok
