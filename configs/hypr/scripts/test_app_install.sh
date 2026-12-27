#!/usr/bin/env bash
#
# Self-check for app-install.sh: drops made-up archives into a throwaway home and asserts that nothing the pill
# didn't install is touched. Harmless stand-ins for the desktop's own commands; no root, no network.

set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
t="$(mktemp -d)"
trap 'rm -rf "$t"' EXIT
export HOME="$t/home" XDG_DATA_HOME="$t/home/.local/share" XDG_STATE_HOME="$t/home/.local/state"
apps="$HOME/Applications" reg="$XDG_DATA_HOME/pillbase/appimages.json"
mkdir -p "$apps" "$t/bin" "$HOME/.config/autostart"
for c in update-desktop-database notify-send fc-cache pkexec awww qs hyprctl; do
	printf '#!/bin/sh\nexit 0\n' >"$t/bin/$c"
done
chmod +x "$t"/bin/*
export PATH="$t/bin:$PATH"

fail() { echo "FAILED: $1" >&2; exit 1; }
install() { bash "$here/app-install.sh" install "$1" 2>/dev/null; }
# archive <file> <version text>: one app called krita in a wrapper folder
archive() {
	rm -rf "$t/a"; mkdir -p "$t/a/krita"; cp /usr/bin/true "$t/a/krita/krita"; echo "$2" >"$t/a/krita/version"
	tar czf "$1" -C "$t/a" krita
}
no_leftovers() { [ -z "$(find "$apps" -maxdepth 1 -name '.installing*')" ] || fail "$1: half an install left behind"; }

# A folder of the user's own with the app's name stays as it is, now and on the next update.
mkdir "$apps/krita"; echo "years of work" >"$apps/krita/my-project.kra"
archive "$t/krita-5.2.0-x86_64.tar.gz" one
[ "$(install "$t/krita-5.2.0-x86_64.tar.gz")" = "$(printf 'app\tkrita\tnew')" ] || fail "install next to an own folder"
[ "$(ls -A "$apps/krita")" = my-project.kra ] || fail "the user's own folder was changed"
[ "$(cat "$apps/krita-2/version")" = one ] || fail "the app isn't in a folder of its own"
grep -qF "Exec=\"$apps/krita-2/krita\"" "$XDG_DATA_HOME/applications/pillbase-krita.desktop" || fail "launcher entry"

archive "$t/krita-5.3.0-x86_64.tar.gz" two
chmod 555 "$t/a/krita"; tar czf "$t/krita-5.3.0-x86_64.tar.gz" -C "$t/a" krita; chmod 755 "$t/a/krita"
[ "$(install "$t/krita-5.3.0-x86_64.tar.gz")" = "$(printf 'app\tkrita\tupdated')" ] || fail "update"
[ "$(cat "$apps/krita-2/version")" = two ] || fail "the update isn't in place"
[ "$(ls "$apps")" = "$(printf 'krita\nkrita-2')" ] || fail "an update made another folder"
[ -f "$apps/krita/my-project.kra" ] || fail "the update took the user's own folder"
no_leftovers update

# An update that can't be copied leaves the version that worked.
printf '#!/bin/sh\necho "cp: No space left on device" >&2; exit 1\n' >"$t/bin/cp"; chmod +x "$t/bin/cp"
if install "$t/krita-5.3.0-x86_64.tar.gz"; then fail "a failed copy counted as installed"; fi
rm "$t/bin/cp"
[ "$(cat "$apps/krita-2/version" 2>/dev/null)" = two ] || fail "a failed update removed the app"
no_leftovers "failed copy"
# The same when the swap itself fails.
printf '#!/bin/sh\ncase "$2" in */new) exit 1 ;; esac\nexec /usr/bin/mv "$@"\n' >"$t/bin/mv"; chmod +x "$t/bin/mv"
if install "$t/krita-5.3.0-x86_64.tar.gz"; then fail "a failed swap counted as installed"; fi
rm "$t/bin/mv"
[ "$(cat "$apps/krita-2/version" 2>/dev/null)" = two ] || fail "a failed swap lost the app"
no_leftovers "failed swap"

# An archive that replaces an AppImage of the same app doesn't take an own folder either.
mkdir "$apps/gimp"; echo mine >"$apps/gimp/mine"; touch "$apps/Gimp-1.AppImage"
jq --arg a "$apps/Gimp-1.AppImage" '.gimp = {name: "gimp", appimagePath: $a, appId: "gimp"}' "$reg" >"$t/r" && mv "$t/r" "$reg"
rm -rf "$t/a"; mkdir -p "$t/a/gimp"; cp /usr/bin/true "$t/a/gimp/gimp"; tar czf "$t/gimp-2.tar.gz" -C "$t/a" gimp
[ "$(install "$t/gimp-2.tar.gz")" = "$(printf 'app\tgimp\tupdated')" ] || fail "archive over an AppImage"
[ "$(ls -A "$apps/gimp")" = mine ] && [ -x "$apps/gimp-2/gimp" ] && [ ! -e "$apps/Gimp-1.AppImage" ] || fail "archive over an AppImage: files"

bash "$here/app-install.sh" remove krita
[ ! -e "$apps/krita-2" ] && [ -f "$apps/krita/my-project.kra" ] || fail "remove"

# A .deb can't aim its payload at a folder outside its own (only unpacked here where apt-get is missing).
if ! command -v apt-get >/dev/null; then
	mkdir -p "$t/d/x" "$t/d/p/usr/bin"; cp /usr/bin/true "$t/d/p/usr/bin/nice-app"; echo planted >"$t/d/p/planted.desktop"
	tar cJf "$t/d/x/data.tar.xz" -C "$t/d/p" .
	echo 2.0 >"$t/d/x/debian-binary"
	for link in _data data unpacked; do ln -s "$HOME/.config/autostart" "$t/d/x/$link"; done
	tar cf "$t/nice-app_1.0_amd64.deb" -C "$t/d/x" debian-binary data.tar.xz _data data unpacked
	install "$t/nice-app_1.0_amd64.deb" >/dev/null || true
	[ -z "$(ls -A "$HOME/.config/autostart")" ] || fail "a .deb wrote outside its folder"
	[ -x "$apps/nice-app/usr/bin/nice-app" ] || fail "the .deb's app isn't installed"
fi

# The answer stays one line with three parts, whatever the file is called.
odd="$t/$(printf 'odd\nna\tme.tar.gz')"
archive "$odd" one
out="$(install "$odd")" || fail "a name with a line break"
[ "$(printf '%s\n' "$out" | wc -l)" = 1 ] && [ "$(printf '%s' "$out" | tr -cd '\t' | wc -c)" = 2 ] || fail "answer: $out"

echo ok
