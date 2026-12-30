#!/usr/bin/env bash
#
# Self-check for wallpaper.sh's lwe_args: a Wallpaper Engine preset keeps its saved
# look with and without a wallpaper-engine.json, and the item's own values win. Then the
# programs sync_scenes and sync_videos would start for each size on screen: stand-ins only write down their arguments.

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

eval "$(sed -n '/^we_fit() {/,/^}/p; /^sync_scenes() {/,/^}/p; /^sync_videos() {/,/^}/p; /^is_scene() {/,/^}/p; /^is_video() {/,/^}/p; /^scene_dir() {/,/^}/p' "$here/wallpaper.sh")"
SCENES="$tmp/scenes" GAME_FILE="$tmp/game" LWE_LOG="$tmp/log/engine.log"
outputs() { printf '%s\n' "${!map[@]}"; }
map_get() { printf '%s\n' "${map[$1]}"; }
pgrep() { return 1; }
sleep() { :; }
setsid() { shift; printf '%s\n' "$*" >>"$tmp/started"; }
linux-wallpaperengine() { :; }
for f in pkill kill lwe_running lwe_stop lwe_check_assets; do eval "$f() { return 1; }"; done
lwe_check_assets() { :; }
declare -A map
a="$tmp/a b/project.json" b="$tmp/b/project.json" v="$tmp/v.mp4" w="$tmp/w.mp4"
mkdir "$tmp/a b" "$tmp/b"; echo '{}' | tee "$a" >"$b"; touch "$v" "$w"
# starts <function>: what it launched, sorted
starts() { : >"$tmp/started"; "$1"; sort "$tmp/started"; }
fits() { jq -n --arg a "$a" --arg b "$b" --arg v "$v" --arg w "$w" "{items: {(\$a): {view: {fit: $1}}, (\$b): {view: {fit: $2}}, (\$v): {view: {fit: $1}}, (\$w): {view: {fit: $2}}}}" >"$WECONF"; }
engine="linux-wallpaperengine --silent --noautomute --fps 30"

# nothing chosen: the very line from before there was a choice, so an update restarts nothing
map=([DP-1]="$a" [DP-2]="$b")
echo '{}' >"$WECONF"
[ "$(starts sync_scenes)" = "$engine --screen-root DP-1 --bg $tmp/a b --scaling fill --screen-root DP-2 --bg $tmp/b --scaling fill" ]
# each screen has its own, in the one process
fits '"fit"' '"stretch"'
[ "$(starts sync_scenes)" = "$engine --screen-root DP-1 --bg $tmp/a b --scaling fit --clamp border --screen-root DP-2 --bg $tmp/b --scaling stretch" ]
fits '"--bad"' '7'
[ "$(starts sync_scenes)" = "$engine --screen-root DP-1 --bg $tmp/a b --scaling fill --screen-root DP-2 --bg $tmp/b --scaling fill" ]

map=([DP-1]="$v" [DP-2]="$w")
base="mpvpaper -p -o no-audio loop-file=inf hwdec=auto"
echo '{}' >"$WECONF"
[ "$(starts sync_videos)" = "$base panscan=1.0 DP-1 $v"$'\n'"$base panscan=1.0 DP-2 $w" ]
fits '"fit"' '"stretch"'
[ "$(starts sync_videos)" = "$base keepaspect=no DP-2 $w"$'\n'"$base panscan=0 DP-1 $v" ]

# a game is open: neither starts, and both do again after it
touch "$GAME_FILE"
[ -z "$(starts sync_videos)" ]
map=([DP-1]="$a" [DP-2]="$b")
[ -z "$(starts sync_scenes)" ]
rm "$GAME_FILE"
[ -n "$(starts sync_scenes)" ]

echo ok
