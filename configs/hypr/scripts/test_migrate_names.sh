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

rm -rf "$t/s" "$t/c" "$t/d"; run; [ "$rc" = 0 ] && [ ! -e "$t/s/ricelin" ]
echo "fresh machine: ok"
