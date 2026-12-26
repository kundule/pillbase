#!/usr/bin/env bash
#
# Self-check for wallpaper.sh's lwe_args: a Wallpaper Engine preset keeps its saved
# look with and without a wallpaper-engine.json, and the item's own values win.

set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

eval "$(sed -n '/^we_volume() {/,/^}/p; /^lwe_args() {/,/^}/p' "$here/wallpaper.sh")"
lwe_has_pause_file() { return 1; }
WECONF="$tmp/wallpaper-engine.json"
scene="$tmp/project.json"
echo '{"preset": {"alignmentz": 150, "skin": "dark"}}' >"$scene"

args() { lwe_args "$scene" | tr '\0' ' '; }
want="--silent --noautomute --fps 30 --zoom 150 --offset-x 0 --offset-y 0 --set-property skin=dark "

[ "$(args)" = "$want" ]
echo '{}' >"$WECONF"
[ "$(args)" = "$want" ]
jq -n --arg k "$scene" '{fps: 60, items: {($k): {props: {skin: "light"}}}}' >"$WECONF"
[ "$(args)" = "--silent --noautomute --fps 60 --zoom 150 --offset-x 0 --offset-y 0 --set-property skin=light " ]

echo ok
