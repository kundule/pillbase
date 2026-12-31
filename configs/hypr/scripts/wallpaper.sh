#!/usr/bin/env bash
set -euo pipefail
# the shell's own (watchdog.sh), not for the wallpaper programs started here
unset MALLOC_CONF

sh "$(dirname "$0")/migrate-names.sh" || true

flags_file="${XDG_STATE_HOME:-$HOME/.local/state}/pillbase/flags.json"
WPDIR=$(jq -r '.wallpaperDir // ""' "$flags_file" 2>/dev/null || echo "")
if [ -z "$WPDIR" ]; then
    # No explicit folder set: adopt an existing collection in the usual spots.
    # Two or more images counts as a collection, a single stray file does not,
    # so an incidental picture never hijacks the default.
    for cand in "$HOME/Pictures/Wallpapers" "$HOME/Pictures/wallpapers" "$HOME/Wallpapers" "$HOME/wallpapers"; do
        [ -d "$cand" ] || continue
        n=$(find "$cand" -maxdepth 1 -type f \( -iname '*.jpg' -o -iname '*.png' -o -iname '*.gif' -o -iname '*.webp' -o -iname '*.mp4' -o -iname '*.webm' -o -iname '*.mkv' -o -iname '*.mov' \) | head -2 | wc -l)
        if [ "$n" -ge 2 ]; then WPDIR="$cand"; break; fi
    done
    if [ -z "$WPDIR" ]; then
        WPDIR="$HOME/Pillbase/wallpapers"
        # installs from before the rename keep their pictures where they are
        [ -d "$WPDIR" ] || [ ! -d "$HOME/Ricelin/wallpapers" ] || WPDIR="$HOME/Ricelin/wallpapers"
    fi
fi
RESOLVED="${XDG_STATE_HOME:-$HOME/.local/state}/pillbase-wallpaper-dir"
printf '%s\n' "$WPDIR" > "$RESOLVED"
# No-op mode for the QML side: re-resolve the folder and exit before touching any daemon state.
[ "${1:-}" = "resolve" ] && exit 0
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/pillbase-wallpaper"
MAP="${XDG_STATE_HOME:-$HOME/.local/state}/pillbase-wallpaper-map"
BAG="${XDG_STATE_HOME:-$HOME/.local/state}/pillbase-wallpaper-bag"
STILL="${XDG_STATE_HOME:-$HOME/.local/state}/pillbase-wallpaper-still.png"
WLOG="${XDG_STATE_HOME:-$HOME/.local/state}/pillbase/wallcolors.log"
SCENES="${XDG_STATE_HOME:-$HOME/.local/state}/pillbase-wallpaper-scenes"
WE="$(dirname "$0")/wallpaper-we.sh"
LWE_LOG="${XDG_STATE_HOME:-$HOME/.local/state}/pillbase/wallpaperengine.log"

is_video() {
    case "${1##*.}" in
        [Mm][Pp]4|[Ww][Ee][Bb][Mm]|[Mm][Kk][Vv]|[Mm][Oo][Vv]) return 0 ;;
        *) return 1 ;;
    esac
}

# Wallpaper Engine scene/web items are picked by their project.json and drawn by linux-wallpaperengine.
is_scene() {
    [ "${1##*/}" = "project.json" ]
}

# Folder linux-wallpaperengine draws for a scene item. A preset item (a project.json with saved option values and a
# "dependency", e.g. Persona 3 Reload's "gndiego") runs its dependency's scene; lwe_args adds the preset's values.
scene_dir() {
    local pj="$1" dep root
    root=$(dirname "$(dirname "$pj")")
    dep=$(jq -r 'if (.preset | type) == "object" then (.dependency // "" | tostring) else "" end' "$pj" 2>/dev/null)
    if [ -n "$dep" ] && [[ "$dep" =~ ^[0-9A-Za-z_-]+$ ]] && [ -f "$root/$dep/project.json" ]; then
        printf '%s\n' "$root/$dep"
    else
        dirname "$pj"
    fi
}

# Writes a png still of a scene's preview to $2, the frame awww shows under it and the palette reads.
scene_still() {
    local prev
    prev=$(bash "$WE" still "$1") || return 1
    make_still "$prev" "$2"
}

ensure_daemon() {
    awww query >/dev/null 2>&1 && return 0
    local attempt i
    for attempt in 1 2 3 4 5; do
        awww-daemon >/dev/null 2>&1 &
        for i in $(seq 1 15); do
            awww query >/dev/null 2>&1 && return 0
            sleep 0.2
        done
    done
    return 1
}

list_pics() {
    find "$WPDIR" -type f \( -iname '*.jpg' -o -iname '*.png' -o -iname '*.gif' -o -iname '*.webp' -o -iname '*.mp4' -o -iname '*.webm' -o -iname '*.mkv' -o -iname '*.mov' \)
}

refill_bag() {
    local current="" shuffled
    [ -r "$STATE" ] && current=$(cat "$STATE")
    shuffled=$(list_pics | shuf)
    [ -n "$shuffled" ] || return 0
    if [ "$(printf '%s\n' "$shuffled" | head -n1)" = "$current" ] && [ "$(printf '%s\n' "$shuffled" | wc -l)" -gt 1 ]; then
        shuffled=$(printf '%s\n' "$shuffled" | tail -n +2; printf '%s\n' "$current")
    fi
    mkdir -p "$(dirname "$BAG")"
    printf '%s\n' "$shuffled" > "$BAG"
}

pop_bag() {
    local line refilled=false
    mkdir -p "$(dirname "$BAG")"
    (
        flock 9
        while :; do
            if [ ! -s "$BAG" ]; then
                [ "$refilled" = true ] && exit 1
                refill_bag
                refilled=true
                [ -s "$BAG" ] || exit 1
            fi
            line=$(head -n1 "$BAG")
            tail -n +2 "$BAG" > "$BAG.tmp" && mv "$BAG.tmp" "$BAG"
            if [ -f "$line" ]; then
                printf '%s\n' "$line"
                exit 0
            fi
        done
    ) 9>"$BAG.lock"
}

outputs() {
    hyprctl monitors -j 2>/dev/null | jq -r '.[].name'
}

focused_output() {
    hyprctl monitors -j 2>/dev/null | jq -r '[.[] | select(.focused)] | first.name // empty'
}

# The main screen: the one chosen in Settings while connected, else DP-1, else the first by name (as lib/wallSound.js mainOf).
main_output() {
    local all want
    all=$(outputs | sort)
    want=$(jq -r '.soundMain // ""' "$WECONF" 2>/dev/null) || want=""
    for want in "$want" DP-1; do
        [ -n "$want" ] && grep -qxF -- "$want" <<<"$all" && { printf '%s\n' "$want"; return; }
    done
    head -n1 <<<"$all"
}

cursor_output() {
    local pos cx cy hit
    pos=$(hyprctl cursorpos 2>/dev/null) || { focused_output; return; }
    cx=${pos%%,*}
    cy=${pos##*, }
    hit=$(hyprctl monitors -j 2>/dev/null | jq -r --argjson cx "$cx" --argjson cy "$cy" \
        'map(select(
            $cx >= .x and $cx < .x + ((if (.transform % 2) == 1 then .height else .width end) / .scale) and
            $cy >= .y and $cy < .y + ((if (.transform % 2) == 1 then .width else .height end) / .scale)
        )) | first.name // empty')
    [ -n "$hit" ] && printf '%s\n' "$hit" || focused_output
}

map_get() {
    awk -F'\t' -v o="$1" '$1 == o { print $2; exit }' "$MAP" 2>/dev/null || true
}

map_put() {
    mkdir -p "$(dirname "$MAP")"
    { awk -F'\t' -v o="$1" '$1 != o' "$MAP" 2>/dev/null || true; printf '%s\t%s\n' "$1" "$2"; } > "$MAP.tmp"
    mv "$MAP.tmp" "$MAP"
}

map_put_all() {
    local o
    mkdir -p "$(dirname "$MAP")"
    : > "$MAP.tmp"
    for o in $(outputs); do
        printf '%s\t%s\n' "$o" "$1" >> "$MAP.tmp"
    done
    mv "$MAP.tmp" "$MAP"
}

make_still() {
    ffmpeg -y -loglevel error -i "$1" -frames:v 1 -f image2 -c:v png "$2.tmp" && mv "$2.tmp" "$2"
}

# Animated picks wave in over their own first frame, then swap to the live
# source with no transition: the frames are identical, so the gif restart and
# the mpvpaper spawn stop reading as a flicker at the end of the wave.
apply_visual() {
    local pic="$1" out="${2:-}" show="$1" st
    local -a oflag=()
    [ -n "$out" ] && oflag=(--outputs "$out")
    if is_scene "$pic"; then
        st="$STILL"
        [ -n "$out" ] && st="${STILL%.png}-$out.png"
        scene_still "$pic" "$st" && show="$st"
        [ "$show" != "$pic" ] || return 0
        awww img ${oflag[@]+"${oflag[@]}"} "$show" \
            --transition-type wave \
            --transition-angle 30 \
            --transition-wave "60,30" \
            --transition-fps 60 \
            --transition-step 90
        return 0
    fi
    case "${pic##*.}" in
        [Mm][Pp]4|[Ww][Ee][Bb][Mm]|[Mm][Kk][Vv]|[Mm][Oo][Vv]|[Gg][Ii][Ff])
            st="$STILL"
            [ -n "$out" ] && st="${STILL%.png}-$out.png"
            make_still "$pic" "$st" && show="$st"
            ;;
    esac
    awww img ${oflag[@]+"${oflag[@]}"} "$show" \
        --transition-type wave \
        --transition-angle 30 \
        --transition-wave "60,30" \
        --transition-fps 60 \
        --transition-step 90
    if [ "$show" != "$pic" ] && ! is_video "$pic"; then
        sleep 0.9
        awww img ${oflag[@]+"${oflag[@]}"} "$pic" --transition-type none
    fi
}

# Live wallpaper settings written by the Settings "Live wallpaper" page and the
# strip's sound button. Keys of .items are the exact paths the map holds (a
# scene's project.json, a video's file), so one entry follows its wallpaper
# onto whichever monitor shows it. A missing file means the old behaviour: muted.
WECONF="${XDG_STATE_HOME:-$HOME/.local/state}/pillbase/wallpaper-engine.json"

# Volume (0-100) a wallpaper plays at, or -1 when it should stay silent. With an output ($2) its own mute counts, there
# (mutedOn) or everywhere (muted); without one only the main switch does, for programs the pill mutes while they run.
we_volume() {
    jq -r --arg k "$1" --arg o "${2:-}" '(.items[$k] // {}) as $i
        | if (.sound // false) and ($o == "" or (($i.muted // false) or (($i.mutedOn // []) | index($o)) | not))
          then (($i.volume // .volume // 15) | floor | if . < 0 then 0 elif . > 100 then 100 else . end)
          else -1 end' "$WECONF" 2>/dev/null || echo -1
}

# How a wallpaper of another shape than the screen is shown: fill (covers it, edges cut off), fit (all of it, black
# bars) or stretch. From the Live tab (items[].view.fit).
we_fit() {
    jq -r --arg k "$1" '.items[$k].view.fit | if . == "fit" or . == "stretch" then . else "fill" end' "$WECONF" 2>/dev/null | grep . || echo fill
}

LWE_PAUSE_FILE="${XDG_RUNTIME_DIR:-/tmp}/pillbase-wallpaper-paused"
# There while a game is open and live wallpapers are to stay closed for it (the pill's WallGame.qml)
GAME_FILE="${XDG_RUNTIME_DIR:-/tmp}/pillbase-wallpaper-game"

# Outputs whose wallpapers keep quiet, written by the pill (WallSound.qml), and what the engine tells it: a file per output,
# 1 when its wallpaper has something to play, 0 when not, and ? from here while a new engine loads.
SOUND_HOLD="${XDG_RUNTIME_DIR:-/tmp}/pillbase-wallpaper-sound-hold"
SOUND_STATUS="${XDG_RUNTIME_DIR:-/tmp}/pillbase-wallpaper-sound"
# How loud each running engine's stream was last set, against the --volume it started with
LEVELS="${XDG_RUNTIME_DIR:-/tmp}/pillbase-wallpaper-levels"
# mpv sockets of the videos: this, the output ("all" for one on every screen) and .sock
VIDEO_SOCK="${XDG_RUNTIME_DIR:-/tmp}/pillbase-wallpaper-video-"

# Whether the installed engine can hold one output's sound (pkgrel 34 on).
lwe_has_sound_hold() {
    if [ -z "${LWE_HOLD_OK:-}" ]; then
        LWE_HOLD_OK=no
        grep -qaF -- '--sound-hold-file' /opt/linux-wallpaperengine/liblinux-wallpaperengine-lib.so 2>/dev/null && LWE_HOLD_OK=yes
    fi
    [ "$LWE_HOLD_OK" = yes ]
}

# Whether the installed engine takes --pause-file (checked once per run).
lwe_has_pause_file() {
    if [ -z "${LWE_PAUSE_OK:-}" ]; then
        LWE_PAUSE_OK=no
        grep -qaF -- '--pause-file' /opt/linux-wallpaperengine/liblinux-wallpaperengine-lib.so 2>/dev/null && LWE_PAUSE_OK=yes
    fi
    [ "$LWE_PAUSE_OK" = yes ]
}

# linux-wallpaperengine flags for one scene ($1) on an output ($2): sound, performance switches and the
# scene's own user properties. Printed NUL-separated for mapfile -d ''.
lwe_args() {
    local vol
    if lwe_has_sound_hold; then vol=$(we_volume "$1"); else vol=$(we_volume "$1" "${2:-*}"); fi
    if [ "$vol" -ge 0 ] 2>/dev/null; then
        printf '%s\0' --volume "$vol"
    else
        printf '%s\0' --silent
    fi
    # The pill mutes wallpaper streams itself while other apps play (WallEngine.qml); the
    # engine's own automute counts paused and sandboxed streams and the other monitors' engines.
    printf '%s\0' --noautomute
    # the pill lists monitors that windows cover in this file (WallCover.qml); engines older than pkgrel 25 lack it
    if lwe_has_pause_file; then
        printf '%s\0' --pause-file "$LWE_PAUSE_FILE"
    fi
    if lwe_has_sound_hold; then
        printf '%s\0' --sound-hold-file "$SOUND_HOLD" --sound-status-dir "$SOUND_STATUS"
    fi
    # a preset's saved option values go first; the item's own Live-tab values override them
    local preset conf
    preset=$(jq -c 'if (.preset | type) == "object" then .preset else {} end' "$1" 2>/dev/null) || preset='{}'
    [ -n "$preset" ] || preset='{}'
    conf=$(cat "$WECONF" 2>/dev/null) || conf='{}'
    [ -n "$conf" ] || conf='{}'
    printf '%s' "$conf" | jq -j --arg k "$1" --argjson preset "$preset" '(.items[$k] // {}) as $i
        | ( ["--fps", (($i.fps // .fps // 30) | floor | tostring)]
          + (if .particles == false then ["--disable-particles"] else [] end)
          + (if .mouse == false then ["--disable-mouse"] else [] end)
          + (if .parallax == false then ["--disable-parallax"] else [] end)
          # framing from the Live tab (items[].view), else the preset zoom/mirror (alignmentz/alignmentfliph)
          + ( ($i.view // {}) as $v
              | (($v.zoom // $preset.alignmentz // 100) | tonumber? // 100) as $z
              | (if $z > 100 then ["--zoom", ($z | if . > 400 then 400 else . end | tostring),
                    "--offset-x", (($v.x // 0) | tonumber? // 0 | tostring),
                    "--offset-y", (($v.y // 0) | tonumber? // 0 | tostring)] else [] end)
              + (if ($v.flip // $preset.alignmentfliph // false) == true then ["--flip-h"] else [] end) )
          # Wallpaper Engine app-level colour correction saved in presets: wec_* (brightness/contrast/saturation/
          # hue, on when wec_e) and wcc_* (colour filter LUT + amount) become engine options, not scene properties
          + (if $preset.wec_e == true then
                ["--color-brightness", ($preset.wec_brs // 50 | tostring), "--color-contrast", ($preset.wec_con // 50 | tostring),
                 "--color-saturation", ($preset.wec_sa // 50 | tostring), "--color-hue", ($preset.wec_hue // 50 | tostring)]
             else [] end)
          + (if (($preset.wcc_v // "") | type) == "string" and (($preset.wcc_v // "") | test("^[A-Za-z0-9_.-]+$"))
                and (($preset.wcc_amt // 100) | tonumber? // 0) > 0 then
                ["--color-lut", $preset.wcc_v, "--color-lut-amount", ($preset.wcc_amt // 100 | tostring)]
             else [] end)
          + [ (($preset | with_entries(select(.value != null))) + ($i.props // {})) | to_entries[]
              | select(.key | test("^[A-Za-z0-9_.-]+$"))
              | select(.key | test("^(wec|wcc)_|^alignment") | not)
              | "--set-property", "\(.key)=\(.value | tostring | gsub("[\n\u0000]"; " "))" ] )
        | map(. + "\u0000") | add // ""' 2>/dev/null || printf '%s\0' --fps 30
}

# Whether a video on output $1 ("*": one on all of them) is to keep quiet, by the pill's list or its own mute.
video_held() {
    local o
    for o in $([ "$1" = "*" ] && outputs || printf '%s\n' "$1"); do
        [ "$(we_volume "$2" "$o")" != -1 ] && ! grep -qxF -- "$o" "$SOUND_HOLD" 2>/dev/null && return 1
    done
    return 0
}

# Whether the running videos ($2) will do for the wanted ones ($1), both sorted lines of output, file and mpv options. One
# that has its sound loaded also does at another volume or silent: the pill sets those over its socket.
videos_do() {
    local d a dm am
    [ "$1" = "$2" ] && return 0
    [ "$(printf '%s\n' "$1" | wc -l)" = "$(printf '%s\n' "$2" | wc -l)" ] || return 1
    while IFS= read -r d <&3 && IFS= read -r a <&4; do
        [ "$d" = "$a" ] && continue
        [ "${d%$'\t'*}" = "${a%$'\t'*}" ] || return 1
        dm=${d##*$'\t'} am=${a##*$'\t'}
        [[ "$am" = *" volume="*" input-ipc-server="* ]] || return 1
        dm=${dm#no-audio }
        [ "${dm%% volume=*}" = "${am%% volume=*}" ] || return 1
    done 3<<< "$1" 4<<< "$2"
}

# The desired video set comes from the map, collapsed to one '*' instance when
# every output plays the same file so a shared video decodes once. The running
# instances are compared with their mpv options too, and changing one monitor's still never restarts another's
# video. Muting and volume don't restart any: the pill sets them over the mpv sockets (WallSound.qml). Only the first
# sound does, as a video starts without its sound track while sound is off. They only start muted
# where that is known already, or where the same file sounds on another output.
sync_videos() {
    local desired="" actual="" o pic outs n_out n_vid opts vol heard=$'\n'
    local base
    outs=$(outputs)
    for o in $outs; do
        pic=$(map_get "$o")
        [ ! -e "$GAME_FILE" ] && [ -n "$pic" ] && [ -f "$pic" ] && is_video "$pic" || continue
        desired+="$o"$'\t'"$pic"$'\n'
    done
    n_out=$(printf '%s\n' "$outs" | sed '/^$/d' | wc -l)
    n_vid=$(printf '%s' "$desired" | sed '/^$/d' | wc -l)
    if [ "$n_vid" -gt 0 ] && [ "$n_vid" = "$n_out" ] && [ "$(printf '%s' "$desired" | cut -f2 | sort -u | wc -l)" = 1 ]; then
        desired="*"$'\t'"$(printf '%s' "$desired" | head -n1 | cut -f2)"$'\n'
    fi
    desired=$(printf '%s' "$desired" | sort | while IFS=$'\t' read -r o pic; do
        [ -n "$o" ] || continue
        base="loop-file=inf hwdec=auto"
        case "$(we_fit "$pic")" in
            fit) base+=" panscan=0" ;;
            stretch) base+=" keepaspect=no" ;;
            *) base+=" panscan=1.0" ;;
        esac
        vol=$(we_volume "$pic")
        if [ "$vol" -ge 0 ] 2>/dev/null; then
            opts="$base volume=$vol audio-client-name=pillbase-wallpaper input-ipc-server=$VIDEO_SOCK${o/#\*/all}.sock"
        else
            opts="no-audio $base"
        fi
        printf '%s\t%s\t%s\n' "$o" "$pic" "$opts"
    done)
    actual=$(for pid in $(pgrep -x mpvpaper 2>/dev/null); do
        mapfile -d '' -t a 2>/dev/null < "/proc/$pid/cmdline" && [ "${#a[@]}" -ge 3 ] && printf '%s\t%s\t%s\n' "${a[-2]}" "${a[-1]}" "${a[-3]% mute=yes}"
    done | sort || true)
    videos_do "$desired" "$actual" && return 0
    if pgrep -x mpvpaper >/dev/null 2>&1; then
        pkill -x mpvpaper 2>/dev/null || true
        for _ in $(seq 1 10); do
            pgrep -x mpvpaper >/dev/null 2>&1 || break
            sleep 0.1
        done
    fi
    rm -f "$VIDEO_SOCK"*.sock
    [ -n "$desired" ] || return 0
    sleep 0.8
    while IFS=$'\t' read -r o pic opts; do
        [ -n "$o" ] || continue
        if [[ "$opts" != no-audio* ]]; then
            if [[ "$heard" = *$'\n'"$pic"$'\n'* ]] || video_held "$o" "$pic"; then opts+=" mute=yes"; else heard+="$pic"$'\n'; fi
        fi
        setsid -f mpvpaper -p -o "$opts" "$o" "$pic" >/dev/null 2>&1 7>&-
    done <<< "$desired"
}

# linux-wallpaperengine processes for the scene outputs: the engine applies sound,
# --fps and --set-property to everything it draws, so outputs share a process only
# when those flags match (each scene keeps its own --bg). $SCENES keeps one argument
# line per running process; only a process whose line changed respawns.
lwe_running() {
    pgrep -f '^\./linux-wallpaperengine' >/dev/null 2>&1 || pgrep -x linux-wallpaper >/dev/null 2>&1
}

lwe_kill() {
    local pids
    [ -n "$*" ] || return 0
    kill "$@" 2>/dev/null || true
    for _ in $(seq 1 20); do
        pids=""
        for p in "$@"; do [ -d "/proc/$p" ] && pids+="$p "; done
        [ -n "$pids" ] || break
        sleep 0.1
    done
}

lwe_stop() {
    pkill -f '^\./linux-wallpaperengine' 2>/dev/null || true
    pkill -x linux-wallpaper 2>/dev/null || true
    for _ in $(seq 1 20); do
        lwe_running || break
        sleep 0.1
    done
    rm -f "$SCENES"
}

# The arguments of a running engine as one line, like those in $SCENES.
lwe_line() {
    local -a a
    mapfile -d '' -t a 2>/dev/null < "/proc/$1/cmdline" && [ "${#a[@]}" -gt 1 ] || return 1
    printf '%q ' "${a[@]:1}"
}

# Such a line without its sound, which comes first: what has to be the same for a running engine to be kept.
lwe_bare() {
    local line=${1#--silent }
    [[ ! "$line" =~ ^--volume\ [0-9]+\ (.*)$ ]] || line=${BASH_REMATCH[1]}
    printf '%s' "$line"
}

# Whether the volume of scene $1 can be set on its stream. The engine plays a video's sound through mpv, which counts
# volume in another way, so a video in a project.json starts again.
lwe_level_ok() {
    command -v pactl >/dev/null 2>&1 || return 1
    case "$(jq -r '.type // "" | ascii_downcase' "$(scene_dir "$1")/project.json" 2>/dev/null)" in
        scene|web) return 0 ;;
        *) return 1 ;;
    esac
}

# Sets the stream of the engine that runs with the arguments $1 to $2 times what it started with. It waits for the stream
# in the background, as an engine opens it a moment after it starts. A new engine needs this too: the sound server gives
# it the level the last one had.
lwe_level() {
    local file
    file="$LEVELS/$(printf '%s' "$1" | cksum | tr ' ' -)"
    [ "${3:-}" = new ] || [ "$(cat "$file" 2>/dev/null || echo 1.0000)" != "$2" ] || return 0
    mkdir -p -m 700 "$LEVELS"
    printf '%s\n' "$2" > "$file"
    (
        for _ in $(seq 1 100); do
            level=$(cat "$file" 2>/dev/null) || exit 0
            for pid in $(pgrep -f '^\./linux-wallpaperengine' 2>/dev/null); do
                [ "$(lwe_line "$pid")" = "$1" ] || continue
                ids=$(lwe_streams "$pid")
                [ -n "$ids" ] || continue
                for id in $ids; do LC_ALL=C pactl set-sink-input-volume "$id" "$level"; done
                # changed again meanwhile: once more
                [ "$level" != "$(cat "$file" 2>/dev/null)" ] || exit 0
            done
            sleep 0.2
        done
    ) </dev/null >/dev/null 2>&1 7>&- &
    disown 2>/dev/null || true
}

# The sound streams of engine process $1. A web wallpaper's belongs to Chromium: its volume was never the engine's to set.
lwe_streams() {
    { LC_ALL=C pactl -f json list clients; LC_ALL=C pactl -f json list sink-inputs; } 2>/dev/null | jq -rs --arg pid "$1" '
        (.[0] | map(select(.properties["application.process.id"] == $pid) | .index | tostring)) as $mine
        | .[1][] | select((.client | tostring) as $c | $mine | index($c))
        | select(.properties["application.name"] == "linux-wallpaperengine") | .index' 2>/dev/null
}

# Whether an engine started with the arguments $1 will do where $2 is wanted, the two being the same but for the sound; it
# prints the level its stream has to have, or nothing when the engine is to be held. $3: 1 when that level can be set.
lwe_reuse() {
    local from to
    [[ "$1" = "--volume "* ]] || return 1
    # silent: the pill has it held, with its sound still loaded, and turning sound on again takes no restart
    if [[ "$2" = "--silent "* ]]; then lwe_has_sound_hold; return; fi
    from=${1#--volume } from=${from%% *} to=${2#--volume } to=${to%% *}
    # a stream can't be made much more than ten times as loud
    [ "$3" = 1 ] && [ "$from" -gt 0 ] && [ "$to" -le $((from * 8)) ] || return 1
    LC_ALL=C awk -v a="$to" -v b="$from" 'BEGIN { printf "%.4f\n", a / b }'
}

sync_scenes() {
    local o pic flags key line next="" pid i group rest level sounding=""
    local -a args
    local -A flags_for=() outs_for=() want=() stiff=() stiff_for=() wanted=() running=()
    local off=""
    # switched off in Settings: the scene's still stays up, without the engine
    [ "$(jq -r '.enabled' "$WECONF" 2>/dev/null)" = false ] && off=1
    [ ! -e "$GAME_FILE" ] || off=1
    for pid in $(pgrep -f '^\./linux-wallpaperengine' 2>/dev/null); do
        line=$(lwe_line "$pid") || continue
        running[$pid]="$line"
        [[ "$line" != "--volume "* ]] || sounding=1
    done
    for o in $(outputs | sort); do
        [ -z "$off" ] || break
        pic=$(map_get "$o")
        [ -n "$pic" ] && [ -f "$pic" ] && is_scene "$pic" || continue
        mapfile -d '' -t args < <(lwe_args "$pic" "$o")
        flags=$(printf '%q ' "${args[@]}")
        group="$flags"
        # one with a volume of its own gets its own process, whatever the volume, so that setting it never regroups them
        if { [ -n "$sounding" ] || [[ "$flags" = "--volume "* ]]; } \
            && jq -e --arg k "$pic" '.items[$k].volume != null' "$WECONF" >/dev/null 2>&1; then
            group+=$'\t'"$pic"
        fi
        flags_for[$group]="$flags"
        lwe_level_ok "$pic" || stiff_for[$group]=1
        outs_for[$group]+="$o"$'\t'"$(we_fit "$pic")"$'\t'"$(scene_dir "$pic")"$'\n'
    done
    if [ "${#flags_for[@]}" -eq 0 ]; then
        { lwe_running || [ -s "$SCENES" ]; } && lwe_stop
        return 0
    fi
    command -v linux-wallpaperengine >/dev/null 2>&1 || return 0
    # Outputs whose engine flags match share one process (one GPU wakeup, one copy of the engine in RAM);
    # $want maps each process's full argument line to the outputs it draws.
    for group in "${!flags_for[@]}"; do
        eval "args=(${flags_for[$group]})"
        key=""
        while IFS=$'\t' read -r o fit line; do
            [ -n "$o" ] || continue
            args+=(--screen-root "$o" --bg "$line" --scaling "$fit")
            # black bars, instead of the picture's last row of pixels drawn out to the edge
            [ "$fit" != fit ] || args+=(--clamp border)
            key+="${key:++}$o"
        done <<< "${outs_for[$group]}"
        line=$(printf '%q ' "${args[@]}")
        want[$line]="$key"
        [ -z "${stiff_for[$group]:-}" ] || stiff[$line]=1
        wanted[$(lwe_bare "$line")]="$line"
    done
    # Stop every engine process that isn't one of the wanted argument lines, or as good as one: a change of volume, or no
    # sound for one that has it loaded, is no reason to start again.
    for pid in "${!running[@]}"; do
        line=${running[$pid]}
        rest=$(lwe_bare "$line")
        key=${wanted[$rest]:-}
        if [ -n "${want[$line]+x}" ]; then
            want[$line]="running"
            [[ "$line" != "--volume "* ]] || lwe_level "$line" 1.0000
        elif [ -n "$key" ] && [ "${want[$key]}" != replaced ] && level=$(lwe_reuse "$line" "$key" "$([ -n "${stiff[$key]:-}" ] || echo 1)"); then
            want[$key]="replaced"
            want[$line]="running"
            [ -z "$level" ] || lwe_level "$line" "$level"
        else
            lwe_kill "$pid"
        fi
    done
    mkdir -p "$(dirname "$LWE_LOG")"
    local -a spawned=()
    for line in "${!want[@]}"; do
        key=${want[$line]}
        [ "$key" = "replaced" ] && continue
        [ "$key" = "running" ] && { next+="$line"$'\n'; continue; }
        next+="$line"$'\n'
        eval "args=($line)"
        if lwe_has_sound_hold; then
            mkdir -p -m 700 "$SOUND_STATUS"
            for o in ${key//+/ }; do printf '?\n' > "$SOUND_STATUS/$o"; done
        fi
        # Hyprland-launched processes may lack XDG_SESSION_TYPE, which the renderer needs to pick Wayland.
        XDG_SESSION_TYPE=wayland setsid -f linux-wallpaperengine "${args[@]}" >"${LWE_LOG%.log}-$key.log" 2>&1 7>&-
        [[ "$line" != "--volume "* ]] || lwe_level "$line" 1.0000 new
        spawned+=("${LWE_LOG%.log}-$key.log")
    done
    printf '%s' "$next" > "$SCENES"
    [ "${#spawned[@]}" -gt 0 ] && lwe_check_assets "${spawned[@]}"
}

# Scenes need the Wallpaper Engine app's own assets folder (shared shaders and materials), which only
# comes with the app installed in Steam; Workshop items alone aren't enough. Without it the engine
# quits at once and the picked scene never shows, so watch the fresh logs and say why, once per pick.
lwe_check_assets() {
    (
        sleep 4
        grep -l -s 'Cannot find a valid assets folder' "$@" >/dev/null || exit 0
        notify-send -u critical -a Pillbase -i preferences-desktop-wallpaper \
            "Live wallpaper can't start" \
            "Scenes need the Wallpaper Engine app installed in Steam, not just Workshop items. In Steam: Library > Wallpaper Engine > Install, then pick the wallpaper again."
    ) </dev/null >/dev/null 2>&1 7>&- &
    disown 2>/dev/null || true
}

# Re-applies sound and engine settings to whatever is showing, nothing else.
# Serialised so a Settings change and a wallpaper pick never race their spawns.
sync_live() {
    mkdir -p "$(dirname "$SCENES")"
    (
        flock 7
        sync_videos
        sync_scenes
    ) 7>"$SCENES.lock"
}

map_has_scene() {
    local o pic
    for o in $(outputs); do
        pic=$(map_get "$o")
        [ -n "$pic" ] && [ -f "$pic" ] && is_scene "$pic" && return 0
    done
    return 1
}

# The palette follows the main screen alone: whatever hangs there drives matugen,
# the global state file and the global still, which the Settings dynamic re-run
# reads as well. Wallpapers on other screens never change the colours.
palette_update() {
    local pmode main pic show mh md
    main=$(main_output)
    pic=""
    [ -n "$main" ] && pic=$(map_get "$main")
    [ -n "$pic" ] || pic=$(cat "$STATE" 2>/dev/null || true)
    [ -n "$pic" ] && [ -f "$pic" ] || return 0
    show="$pic"
    if is_video "$pic"; then
        make_still "$pic" "$STILL" && show="$STILL" || return 0
    elif is_scene "$pic"; then
        scene_still "$pic" "$STILL" && show="$STILL" || return 0
    fi
    mkdir -p "$(dirname "$STATE")"
    printf '%s\n' "$pic" > "$STATE"
    pmode=$(jq -r '.paletteMode // "static"' "$flags_file" 2>/dev/null || echo static)
    mkdir -p "$(dirname "$WLOG")"
    if [ "$pmode" = "manual" ]; then
        mh=$(jq -r '.manualHue // 30' "$flags_file" 2>/dev/null || echo 30)
        md=$(jq -r 'if .manualDark == false then "light" else "dark" end' "$flags_file" 2>/dev/null || echo dark)
        ms=$(jq -r '.manualSat // 0.5' "$flags_file" 2>/dev/null || echo 0.5)
        python3 "$(dirname "$0")/wallcolors.py" --hue "$mh" "$md" "$ms" >>"$WLOG" 2>&1 || true
    else
        python3 "$(dirname "$0")/wallcolors.py" "$show" >>"$WLOG" 2>&1 || true
    fi
    busctl --user call com.mitchellh.ghostty /com/mitchellh/ghostty org.gtk.Actions \
        Activate "sava{sv}" reload-config 0 0 >/dev/null 2>&1 || true
}

map_has_video() {
    local o pic
    for o in $(outputs); do
        pic=$(map_get "$o")
        if [ -n "$pic" ] && [ -f "$pic" ] && is_video "$pic"; then
            return 0
        fi
    done
    return 1
}

restore_all() {
    local o pic any=false
    for o in $(outputs); do
        pic=$(map_get "$o")
        [ -n "$pic" ] && [ -f "$pic" ] || pic=$(cat "$STATE" 2>/dev/null || true)
        [ -n "$pic" ] && [ -f "$pic" ] || pic=$(pop_bag) || continue
        map_put "$o" "$pic"
        apply_visual "$pic" "$o"
        any=true
    done
    [ "$any" = true ] || exit 0
    sync_live
    palette_update
    exit 0
}

# Another screen became the main one: its wallpaper sets the colours, unless they come from that one already.
if [ "${1:-}" = "palette" ]; then
    pic=$(map_get "$(main_output)")
    [ -z "$pic" ] || [ "$pic" = "$(cat "$STATE" 2>/dev/null)" ] || palette_update
    exit 0
fi

daemon_was_running=true
awww query >/dev/null 2>&1 || daemon_was_running=false
ensure_daemon || exit 0

cmd="${1:-}"
target=""

if [ "$cmd" = "init" ]; then
    if [ ! -s "$MAP" ] && [ -s "$STATE" ]; then
        pic=$(cat "$STATE")
        [ -f "$pic" ] && map_put_all "$pic"
    fi
    if [ "$daemon_was_running" = true ]; then
        if map_has_video && ! pgrep -x mpvpaper >/dev/null 2>&1; then
            sync_videos
        fi
        if map_has_scene && ! lwe_running; then
            rm -f "$SCENES"
            sync_scenes
        fi
        exit 0
    fi
    restore_all
elif [ "$cmd" = "media" ]; then
    # Settings or the strip changed sound or engine options: respawn only what they touch.
    sync_live
    exit 0
elif [ "$cmd" = "set" ]; then
    pic="${2:-}"
    [ -f "$pic" ] || exit 1
    target="${3:-}"
    [ "$target" = "all" ] && target=""
else
    scope=$(jq -r '.randomScope // "all"' "$flags_file" 2>/dev/null || echo all)
    if [ "$scope" = "cursor" ]; then
        target=$(cursor_output)
    fi
    pic=$(pop_bag) || exit 0
fi

[ -n "$pic" ] || exit 0

if [ -n "$target" ]; then
    map_put "$target" "$pic"
else
    map_put_all "$pic"
fi

apply_visual "$pic" "$target"
sync_live
if [ -z "$target" ] || [ "$target" = "$(main_output)" ]; then palette_update; fi
