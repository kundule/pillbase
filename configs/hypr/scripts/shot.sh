#!/usr/bin/env bash
#
# Quick screenshot through rishot. rishot's own picker takes the shot (drag a
# region, click a window or the desktop; or click a monitor), skipping its
# editor. The shot is saved to ~/Pictures/Screenshots, copied to the clipboard,
# and a toast offers two follow-ups:
#
#   Copy text  runs tesseract over the shot and puts the text on the clipboard
#   Pin        floats the shot on screen above every window
#
# To annotate, use rishot itself (Super+Home): its editor does that.
#
# Usage: shot.sh [region|monitor]
#        shot.sh act <ocr|pin> <file> [geometry]   (run one follow-up directly)
#
# notify-send -A blocks until the toast is answered or dismissed, so this script
# lives as long as the toast does, an hour at most. That is what lets the toast
# buttons work.

set -u

dir="${PILLBASE_SHOT_DIR:-${XDG_PICTURES_DIR:-$HOME/Pictures}/Screenshots}"

note() { notify-send -a Screenshot -t 2500 "$@"; }

act() {
	local what="$1" file="$2" geom="${3:-}"
	case "$what" in
	ocr)
		if ! command -v tesseract >/dev/null; then
			note "Copy text needs tesseract" "Install tesseract and its language data"
			return 1
		fi
		# Every installed language, as rishot --text does, unless PILLBASE_OCR_LANG picks some.
		local langs="${PILLBASE_OCR_LANG:-}"
		[ -n "$langs" ] || langs="$(tesseract --list-langs 2>/dev/null | tail -n +2 | grep -vx osd | paste -s -d+ -)"
		local text
		text="$(tesseract "$file" - ${langs:+-l "$langs"} 2>/dev/null | tr -d '\f' | sed -e 's/[[:space:]]*$//')"
		if [ -z "${text//[[:space:]]/}" ]; then
			note "No text found" "Nothing readable in that screenshot"
			return 1
		fi
		printf '%s' "$text" | wl-copy --type 'text/plain;charset=utf-8'
		local lines
		lines="$(printf '%s\n' "$text" | grep -c .)"
		note "Text copied" "$lines line$([ "$lines" = 1 ] || echo s) on the clipboard"
		;;
	pin)
		qs -c pill ipc call pill pin "$file" "$geom" >/dev/null 2>&1 \
			|| note "Couldn't pin" "The pill isn't running"
		;;
	*)
		echo "unknown action: $what" >&2
		return 2
		;;
	esac
}

if [ "${1:-}" = act ]; then
	shift
	act "$@"
	exit $?
fi

mode="${1:-region}"
case "$mode" in
region | monitor) ;;
*)
	echo "usage: shot.sh [region|monitor]" >&2
	exit 2
	;;
esac

if ! command -v rishot >/dev/null; then
	note "Screenshots need rishot" "Install it from Settings or the Pillbase installer"
	exit 1
fi

mkdir -p "$dir"
stamp="$(date +%Y-%m-%d_%H-%M-%S)"
file="$dir/$stamp.png"
n=2
while [ -e "$file" ]; do file="$dir/${stamp}_$n.png"; n=$((n + 1)); done

# Escape, right-click or a second press while rishot is up: no shot, no toast.
if ! rishot "$mode" --raw >"$file" 2>/dev/null || [ ! -s "$file" ]; then
	rm -f "$file"
	exit 0
fi
wl-copy --type image/png <"$file"

# rishot doesn't say where the shot came from, so the pin opens centred on the
# focused monitor ("x,y 0x0": a point to place it by, the image's own size).
geom="$(hyprctl monitors -j 2>/dev/null | jq -r '.[] | select(.focused)
	| "\((.x + .width / .scale / 2) | floor),\((.y + .height / .scale / 2) | floor) 0x0"' | head -n1)"

picked="$(timeout 1h notify-send -a Screenshot -i "$file" \
	-A ocr="Copy text" -A pin=Pin \
	"Screenshot copied" "Saved to ${file/#$HOME/\~}")"

[ -n "$picked" ] && act "$picked" "$file" "$geom"
exit 0
