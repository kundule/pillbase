#!/bin/sh
#
# Pillbase used to keep Ricelin's names for its files. Move saved settings, colours and backups to the
# pillbase names, once, and leave a link at each old name, so older code (a revert, a watchdog from before
# the update, a config file the user edited) still finds them.
#
# Safe to run at any time: a name that already links to the new one is done. The first time, anything else at the
# old name is the user's data, so if something new was written beside it first, that is set aside as *.new-<time>.
# After that the new name holds the current data, and an old one that reappears, from a backup, is set aside
# as *.old-<time> instead.
# Exits 10 when it moved something, 0 when there was nothing to do.

state="${XDG_STATE_HOME:-$HOME/.local/state}"
cache="${XDG_CACHE_HOME:-$HOME/.cache}"
data="${XDG_DATA_HOME:-$HOME/.local/share}"
run="${XDG_RUNTIME_DIR:-/tmp}"
scripts=$(CDPATH= cd "$(dirname "$0")" && pwd)
moved=0
done_mark="$state/pillbase-migrated"

mkdir -p "$state" "$cache" "$data"
if command -v flock >/dev/null 2>&1; then
    exec 8>"$run/pillbase-migrate-$(id -u).lock"
    flock -w 20 8 || exit 0
fi

# move <folder> <old name> <new name>
move() {
    old="$1/$2"; new="$1/$3"
    [ -e "$old" ] || return 0
    [ -L "$old" ] && [ "$(readlink -f "$old")" = "$(readlink -f "$new")" ] && return 0
    if [ -e "$new" ] || [ -L "$new" ]; then
        if [ -e "$done_mark" ]; then
            mv "$old" "$old.old-$(date +%Y%m%d-%H%M%S)-$$" && ln -s "$3" "$old"
            return 0
        fi
        mv "$new" "$new.new-$(date +%Y%m%d-%H%M%S)-$$" || return 0
    fi
    mv "$old" "$new" || return 0
    ln -s "$3" "$old"
    moved=1
}

move "$state" ricelin pillbase
for f in "$state"/ricelin-wallpaper*; do
    [ -e "$f" ] || continue
    case $f in *.old-*) continue ;; esac
    name=${f##*/}
    move "$state" "$name" "pillbase-${name#ricelin-}"
done
move "$cache" ricelin pillbase
move "$cache" ricelin-wp-thumbs pillbase-wp-thumbs
move "$data" ricelin-update pillbase-update
move "$data" ricelin-update-backup pillbase-update-backup
[ -e "$done_mark" ] || : > "$done_mark"

# ~/.local/share/pillbase can already be the installer's checkout, so only the AppImage list moves into it.
for name in appimages appimages.json; do
    old="$data/ricelin/$name"
    [ -e "$old" ] && [ ! -L "$old" ] && [ ! -e "$data/pillbase/$name" ] || continue
    mkdir -p "$data/pillbase"
    mv "$old" "$data/pillbase/$name" && ln -s "../pillbase/$name" "$old" && moved=1
done

# A watchdog started before the update still looks for the heartbeat under its old name.
if [ -n "${XDG_RUNTIME_DIR:-}" ]; then
    for name in pill lock; do
        beat="$run/ricelin-$name-alive"
        [ -e "$beat" ] && [ ! -L "$beat" ] && ln -sfn "pillbase-$name-alive" "$beat"
    done
    # and a live wallpaper that is already running, for its pause file
    pause="$run/ricelin-wallpaper-paused"
    if [ -e "$pause" ] && [ ! -L "$pause" ]; then
        mv -f "$pause" "$run/pillbase-wallpaper-paused" && ln -s pillbase-wallpaper-paused "$pause"
    fi
fi

entry="$data/applications/ricelin-settings.desktop"
target="$scripts/../../quickshell/pill/App/pillbase-settings.desktop"
if [ -L "$entry" ] && [ -f "$target" ]; then
    rm -f "$entry"
    [ -e "$data/applications/pillbase-settings.desktop" ] \
        || ln -sfn "${XDG_CONFIG_HOME:-$HOME/.config}/quickshell/pill/App/pillbase-settings.desktop" "$data/applications/pillbase-settings.desktop"
fi
if [ -L "$HOME/.local/bin/ricelin" ] && [ ! -e "$HOME/.local/bin/pillbase" ] && [ ! -L "$HOME/.local/bin/pillbase" ]; then
    ln -s "${XDG_CONFIG_HOME:-$HOME/.config}/hypr/scripts/pillbase" "$HOME/.local/bin/pillbase"
fi

[ "$moved" = 1 ] && exit 10
exit 0
