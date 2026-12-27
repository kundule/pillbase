#!/usr/bin/env bash
# Wallpaper Engine bridge for the pill's wallpaper strip and wallpaper.sh.
#
#   wallpaper-we.sh list        one TSV row per usable item:
#                               mtime  path  title  thumb  kind  anim
#                               (none while Wallpaper Engine is off in Settings)
#   wallpaper-we.sh still <p>   print a still image path for an item's project.json
#
# Scene and web items are addressed by their project.json and rendered by
# linux-wallpaperengine; video items are addressed by their video file so the
# normal mpvpaper path plays them. "application" items cannot run here and are skipped.
set -uo pipefail

MAGICK_CONFIGURE_PATH="$(dirname "$0")/magick-policy"
export MAGICK_CONFIGURE_PATH

steam_roots() {
    local r
    for r in "$HOME/.local/share/Steam" "$HOME/.steam/steam" \
             "$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam"; do
        [ -d "$r/steamapps" ] && readlink -f "$r"
    done | sort -u
}

item_dirs() {
    local r
    for r in $(steam_roots); do
        for d in "$r/steamapps/workshop/content/431960"/*/ \
                 "$r/steamapps/common/wallpaper_engine/projects/defaultprojects"/*/ \
                 "$r/steamapps/common/wallpaper_engine/projects/myprojects"/*/; do
            [ -f "$d/project.json" ] && printf '%s\n' "${d%/}"
        done
    done
}

cache="${XDG_CACHE_HOME:-$HOME/.cache}/pillbase-wp-thumbs"

# Thumb for an item dir, built once from its preview image (first frame for gifs).
thumb_for() {
    local dir="$1" prev="$2" id thumb
    id="we-$(basename "$dir")"
    thumb="$cache/$id.png"
    if [ -n "$prev" ] && [ -f "$dir/$prev" ] && { [ ! -s "$thumb" ] || [ "$dir/$prev" -nt "$thumb" ]; }; then
        mkdir -p "$cache"
        magick "$dir/$prev[0]" -strip -resize 512x "png:$thumb.tmp" 2>/dev/null \
            && mv "$thumb.tmp" "$thumb" || rm -f "$thumb.tmp"
    fi
    printf '%s' "$thumb"
}

# The switch in Settings > Wallpaper > Live; until it is used, on when the engine is installed.
enabled() {
    local conf="${XDG_STATE_HOME:-$HOME/.local/state}/pillbase/wallpaper-engine.json"
    case "$(jq -r '.enabled' "$conf" 2>/dev/null)" in
        true) return 0 ;;
        false) return 1 ;;
    esac
    command -v linux-wallpaperengine >/dev/null 2>&1
}

cmd_list() {
    enabled || return 0
    local dir meta type title prev file dep thumb anim path
    while IFS= read -r dir; do
        meta=$(jq -r '[(.type // "" | ascii_downcase), (.title // ""), (.preview // ""), (.file // ""),
            (if (.preset | type) == "object" then (.dependency // "" | tostring) else "" end)]
            | map(tostring | gsub("[\t\n\u001f]"; " ")) | join("\u001f")' \
            "$dir/project.json" 2>/dev/null) || continue
        # unit separator, not tab: IFS whitespace would merge the empty type field of a preset
        IFS=$'\x1f' read -r type title prev file dep <<< "$meta"
        # A preset (Persona 3 Reload's "gndiego", "dark hour train main protag") is a project.json with saved
        # option values and a "dependency" on the wallpaper it runs on; it has no type of its own.
        if [ -z "$type" ] && [ -n "$dep" ]; then
            [ -f "$(dirname "$dir")/$dep/project.json" ] || continue
            type=$(jq -r '.type // "" | ascii_downcase' "$(dirname "$dir")/$dep/project.json" 2>/dev/null)
            [ "$type" = "scene" ] || [ "$type" = "web" ] || continue
        fi
        case "$type" in
            scene|web) path="$dir/project.json" ;;
            video)
                [ -n "$file" ] && [ -f "$dir/$file" ] || continue
                path="$dir/$file" ;;
            *) continue ;;
        esac
        [ -n "$title" ] || title=$(basename "$dir")
        title=${title//$'\t'/ }
        thumb=$(thumb_for "$dir" "$prev")
        anim=""
        case "$prev" in *.[Gg][Ii][Ff]) [ -f "$dir/$prev" ] && anim="$dir/$prev" ;; esac
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
            "$(stat -c %Y "$dir/project.json")" "$path" "$title" "$thumb" "$type" "$anim"
    done < <(item_dirs)
}

# A still for an item's project.json: its cached thumb at full preview size.
cmd_still() {
    local pj="$1" dir prev
    dir=$(dirname "$pj")
    prev=$(jq -r '.preview // ""' "$pj" 2>/dev/null)
    [ -n "$prev" ] && [ -f "$dir/$prev" ] || exit 1
    printf '%s\n' "$dir/$prev"
}

case "${1:-}" in
    list) cmd_list ;;
    still) cmd_still "${2:?project.json path}" ;;
    *) echo "usage: $0 list | still <project.json>" >&2; exit 2 ;;
esac
