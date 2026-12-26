#!/bin/sh
# Self-test for migrate-names.sh in a throwaway home.
set -eu
here=$(CDPATH= cd "$(dirname "$0")" && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
export HOME="$t" XDG_STATE_HOME="$t/s" XDG_CACHE_HOME="$t/c" XDG_DATA_HOME="$t/d" XDG_RUNTIME_DIR="$t/r" XDG_CONFIG_HOME="$t/cfg"
mkdir -p "$t/r" "$t/s/ricelin" "$t/s/pillbase" "$t/c/ricelin" "$t/d/ricelin/appimages" "$t/d/pillbase/.git" "$t/d/applications" "$t/.local/bin"
run() { rc=0; sh "$here/migrate-names.sh" || rc=$?; }

echo mine > "$t/s/ricelin/flags.json"
echo defaults > "$t/s/pillbase/flags.json"      # a new pill wrote its defaults first
echo a.png > "$t/s/ricelin-wallpaper"
echo dir > "$t/s/ricelin-wallpaper-dir"
echo '{}' > "$t/d/ricelin/appimages.json"
echo 1 > "$t/r/ricelin-pill-alive"
ln -s /nowhere "$t/d/applications/ricelin-settings.desktop"
ln -s /nowhere "$t/.local/bin/ricelin"

run; [ "$rc" = 10 ]
[ "$(cat "$t/s/pillbase/flags.json")" = mine ]
[ "$(cat "$t/s/ricelin/flags.json")" = mine ]
[ "$(cat "$t"/s/pillbase.new-*/flags.json)" = defaults ]
[ "$(cat "$t/s/pillbase-wallpaper")" = a.png ] && [ -L "$t/s/ricelin-wallpaper" ]
[ "$(cat "$t/s/pillbase-wallpaper-dir")" = dir ]
[ -d "$t/d/pillbase/.git" ] && [ -f "$t/d/pillbase/appimages.json" ] && [ -f "$t/d/ricelin/appimages.json" ]
[ -d "$t/c/pillbase" ] && [ -L "$t/c/ricelin" ]
[ "$(readlink "$t/r/ricelin-pill-alive")" = pillbase-pill-alive ]
[ ! -L "$t/d/applications/ricelin-settings.desktop" ] && [ -L "$t/d/applications/pillbase-settings.desktop" ]
[ -L "$t/.local/bin/pillbase" ]
echo "moves everything, the user's settings win: ok"

run; [ "$rc" = 0 ]
echo "second run does nothing: ok"

# reverted code writes through the old name
echo changed > "$t/s/ricelin/flags.json"
[ "$(cat "$t/s/pillbase/flags.json")" = changed ]
echo "old names keep working: ok"

# a restored backup brings the old names back as real files
rm "$t/s/ricelin" "$t/s/ricelin-wallpaper"; mkdir "$t/s/ricelin"
echo backup > "$t/s/ricelin/flags.json"; echo old.png > "$t/s/ricelin-wallpaper"
run; run; [ "$rc" = 0 ]
[ "$(cat "$t/s/pillbase/flags.json")" = changed ] && [ "$(cat "$t/s/ricelin/flags.json")" = changed ]
[ "$(cat "$t"/s/ricelin.old-*/flags.json)" = backup ] && [ "$(cat "$t/s/pillbase-wallpaper")" = a.png ]
[ "$(ls "$t/s" | grep -c old-)" = 2 ]
echo "a reappearing old folder is set aside: ok"

# the old folder is a link to somewhere else, as dotfile managers make
rm -rf "$t/s"; mkdir -p "$t/s/pillbase" "$t/dots"; echo mine > "$t/dots/flags.json"; ln -s ../dots "$t/s/ricelin"
run; [ "$rc" = 10 ] && [ "$(cat "$t/s/pillbase/flags.json")" = mine ] && [ "$(readlink "$t/s/ricelin")" = pillbase ]
echo "a linked folder moves too: ok"

rm -rf "$t/s" "$t/c" "$t/d"; run; [ "$rc" = 0 ] && [ ! -e "$t/s/ricelin" ]
echo "fresh machine: ok"
