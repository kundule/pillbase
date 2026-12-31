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
lwe_has_sound_hold() { return 1; }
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

eval "$(sed -n '/^we_fit() {/,/^}/p; /^sync_scenes() {/,/^}/p; /^sync_videos() {/,/^}/p; /^video_held() {/,/^}/p; /^is_scene() {/,/^}/p; /^is_video() {/,/^}/p; /^scene_dir() {/,/^}/p; /^videos_do() {/,/^}/p; /^lwe_bare() {/,/^}/p; /^lwe_level_ok() {/,/^}/p; /^lwe_reuse() {/,/^}/p' "$here/wallpaper.sh")"
pactl() { :; }
# the engines that run: process id -> arguments as one line; the levels set, one per line
declare -A engines=()
lwe_line() { [ -n "${engines[$1]:-}" ] && printf '%s' "${engines[$1]}"; }
lwe_kill() { printf 'stopped %s\n' "$1" >>"$tmp/started"; }
lwe_level() { printf '%s%s\n' "$2" "${3:+ $3}" >>"$tmp/levels"; }
SCENES="$tmp/scenes" GAME_FILE="$tmp/game" LWE_LOG="$tmp/log/engine.log" SOUND_HOLD="$tmp/hold" SOUND_STATUS="$tmp/status" VIDEO_SOCK="$tmp/video-"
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

# sound on. An engine that can't hold one output's sound gets a muted wallpaper silent, in a process of its own...
conf() { jq -n --arg a "$a" --arg b "$b" --arg v "$v" --arg w "$w" "$1" >"$WECONF"; }
engine="linux-wallpaperengine --volume 15 --noautomute"
scenes="--screen-root DP-1 --bg $tmp/a b --scaling fill --screen-root DP-2 --bg $tmp/b --scaling fill"
conf '{sound: true, items: {($a): {muted: true}}}'
[ "$(starts sync_scenes)" = "linux-wallpaperengine --silent --noautomute --fps 30 --screen-root DP-1 --bg $tmp/a b --scaling fill
$engine --fps 30 --screen-root DP-2 --bg $tmp/b --scaling fill" ]
[ ! -e "$SOUND_STATUS" ]
conf '{sound: true, items: {($b): {mutedOn: ["DP-2"]}}}'
starts sync_scenes | grep -q -- "--silent.* DP-2"
# ... and one that can is started the same way whatever is muted, and counts as loading
lwe_has_sound_hold() { return 0; }
held="$engine --sound-hold-file $tmp/hold --sound-status-dir $tmp/status --fps 30 $scenes"
[ "$(starts sync_scenes)" = "$held" ]
[ "$(cat "$tmp/status/DP-1" "$tmp/status/DP-2")" = $'?\n?' ]
conf '{sound: true}'
[ "$(starts sync_scenes)" = "$held" ]
conf '{sound: false}'
starts sync_scenes | grep -q -- "--silent"

# videos: a socket each, and quiet from the start where the pill, the wallpaper's own mute or its twin says so
map=([DP-1]="$v" [DP-2]="$w")
video() { echo "mpvpaper -p -o loop-file=inf hwdec=auto panscan=1.0 volume=15 audio-client-name=pillbase-wallpaper input-ipc-server=$tmp/video-$1.sock"; }
conf '{sound: true}'
[ "$(starts sync_videos)" = "$(video DP-1) DP-1 $v"$'\n'"$(video DP-2) DP-2 $w" ]
echo DP-2 >"$SOUND_HOLD"
[ "$(starts sync_videos)" = "$(video DP-1) DP-1 $v"$'\n'"$(video DP-2) mute=yes DP-2 $w" ]
rm "$SOUND_HOLD"
conf '{sound: true, items: {($v): {muted: true}, ($w): {mutedOn: ["DP-1"]}}}'
[ "$(starts sync_videos)" = "$(video DP-1) mute=yes DP-1 $v"$'\n'"$(video DP-2) DP-2 $w" ]
map=([DP-1]="$v" [DP-2]="$v" [DP-3]="$a")
conf '{sound: true}'
[ "$(starts sync_videos)" = "$(video DP-1) DP-1 $v"$'\n'"$(video DP-2) mute=yes DP-2 $v" ]
# one for all screens is quiet only when all of them are
map=([DP-1]="$v" [DP-2]="$v")
echo DP-2 >"$SOUND_HOLD"
[ "$(starts sync_videos)" = "$(video all) * $v" ]
echo DP-1 >>"$SOUND_HOLD"
[ "$(starts sync_videos)" = "$(video all) mute=yes * $v" ]
# what runs already stays, muted or not
rm "$SOUND_HOLD"
for m in "" " mute=yes"; do
    opts="$(video all)$m"; opts="${opts#mpvpaper -p -o }"
    mkfifo "$tmp/fifo"
    bash -c 'read -r <"$0"' "$tmp/fifo" -o "$opts" "*" "$v" & running=$!
    pgrep() { echo "$running"; }
    [ -z "$(starts sync_videos)" ]
    echo >"$tmp/fifo"; wait "$running"; rm "$tmp/fifo"
done
pgrep() { return 1; }

# running videos: another volume or no sound keeps them; the first sound, another file or another framing doesn't
map=([DP-1]="$v" [DP-2]="$w")
one=$'DP-1\t'"$v"$'\t' two=$'DP-2\t'"$w"$'\t'
loud() { echo "loop-file=inf hwdec=auto panscan=1.0 volume=$1 audio-client-name=pillbase-wallpaper input-ipc-server=$tmp/video-$2.sock"; }
mute="no-audio loop-file=inf hwdec=auto panscan=1.0"
runs="$one$(loud 15 DP-1)"$'\n'"$two$(loud 15 DP-2)"
videos_do "$one$(loud 80 DP-1)"$'\n'"$two$(loud 0 DP-2)" "$runs"
videos_do "$one$mute"$'\n'"$two$mute" "$runs"
videos_do "$one$mute" "$one$mute"
! videos_do "$one$(loud 15 DP-1)" "$one$mute" || exit 1
! videos_do "$one$(loud 15 DP-1)" "$runs" || exit 1
! videos_do "" "$runs" || exit 1
! videos_do "$one$(loud 15 DP-1)"$'\n'"DP-2"$'\t'"$v"$'\t'"$(loud 15 DP-2)" "$runs" || exit 1
! videos_do "$one${mute/panscan=1.0/panscan=0}"$'\n'"$two$mute" "$runs" || exit 1

# running scenes, in the same way. sees <process id>=<arguments>...: what sync_scenes starts, stops and sets then
map=([DP-1]="$a" [DP-2]="$b")
echo '{"type": "scene"}' | tee "$a" >"$b"
pgrep() { [ "${#engines[@]}" -gt 0 ] && printf '%s\n' "${!engines[@]}"; }
line() { local x; x=$(starts sync_scenes | sed -n 's/^linux-wallpaperengine //p'); [ "$(wc -l <<<"$x")" = 1 ]; tail -n1 "$SCENES"; }
sees() { : >"$tmp/levels"; starts sync_scenes | cut -d' ' -f1-3; sort "$tmp/levels"; }
conf '{sound: true, volume: 20}'
engines=(); from=$(line)
engines=([41]="$from")
[ "$(sees)" = "1.0000" ]
conf '{sound: true, volume: 30}'
[ "$(sees)" = "1.5000" ]
[ "$(cat "$SCENES")" = "$from" ]
conf '{sound: true, volume: 0}'
[ "$(sees)" = "0.0000" ]
conf '{volume: 30}'
[ -z "$(sees)" ]
[ "$(cat "$SCENES")" = "$from" ]
# an engine that can't be held is started again without sound
lwe_has_sound_hold() { return 1; }
conf '{sound: true, volume: 20}'
engines=(); old=$(line); engines=([41]="$old")
conf '{volume: 20}'
[ "$(sees)" = "linux-wallpaperengine --silent --noautomute"$'\n'"stopped 41" ]
lwe_has_sound_hold() { return 0; }
# started silent, or far too quiet, or with other options
engines=([41]="--silent ${from#--volume 20 }")
conf '{sound: true, volume: 20}'
[ "$(sees)" = "linux-wallpaperengine --volume 20"$'\n'"stopped 41"$'\n'"1.0000 new" ]
engines=([41]="$from")
conf '{sound: true, volume: 20, fps: 60}'
[ "$(sees)" = "linux-wallpaperengine --volume 20"$'\n'"stopped 41"$'\n'"1.0000 new" ]
engines=([41]="--volume 5 ${from#--volume 20 }")
conf '{sound: true, volume: 41}'
[ "$(sees)" = "linux-wallpaperengine --volume 41"$'\n'"stopped 41"$'\n'"1.0000 new" ]
engines=([41]="--volume 0 ${from#--volume 20 }")
[ "$(sees)" = "linux-wallpaperengine --volume 41"$'\n'"stopped 41"$'\n'"1.0000 new" ]
# a volume of its own: a process of its own, once, and then none for any volume or for sound going off
engines=()
own() { conf "{sound: $1, volume: 20, items: {(\$b): {volume: $2}}}"; }
own true 20; sees >/dev/null
[ "$(wc -l <"$SCENES")" = 2 ]
engines=([41]="$(grep DP-1 "$SCENES")" [42]="$(grep DP-2 "$SCENES")")
own true 50
[ "$(sees)" = $'1.0000\n2.5000' ]
own false 50
[ -z "$(sees)" ]
# a video in a project.json counts its volume in another way
echo '{"type": "Video"}' | tee "$a" >"$b"
engines=([41]="$from")
conf '{sound: true, volume: 30}'
[ "$(sees)" = "linux-wallpaperengine --volume 30"$'\n'"stopped 41"$'\n'"1.0000 new" ]
conf '{volume: 30}'
[ -z "$(sees)" ]

echo ok
