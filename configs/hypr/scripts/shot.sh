#!/usr/bin/env bash
#
# Print key screenshot. Grabs a region (default), the focused screen or the
# active window, saves it to ~/Pictures/Screenshots, copies it to the clipboard
# and raises a toast with three follow-ups:
#
#   Annotate   opens the shot in satty; saving there overwrites the file and copies it again
#   Copy text  runs tesseract over the shot and puts the text on the clipboard
#   Pin        floats the shot on screen, where it was taken, above every window
#
# Usage: shot.sh [region|screen|window]
#        shot.sh act <annotate|ocr|pin> <file> [geometry]   (run one follow-up directly)
#
# notify-send -A blocks until the toast is answered or dismissed, so this script
# lives as long as the toast does. That is what lets the toast buttons work.

set -u

dir="${PILLBASE_SHOT_DIR:-${XDG_PICTURES_DIR:-$HOME/Pictures}/Screenshots}"
ocr_lang="${PILLBASE_OCR_LANG:-eng}"

note() { notify-send -a Screenshot -t 2500 "$@"; }

act() {
	local what="$1" file="$2" geom="${3:-}"
	case "$what" in
	annotate)
		if ! command -v satty >/dev/null; then
			note "Annotate needs satty" "Install the satty package"
			return 1
		fi
		satty --filename "$file" --output-filename "$file" --copy-command wl-copy
		;;
	ocr)
		if ! command -v tesseract >/dev/null; then
			note "Copy text needs tesseract" "Install tesseract and its English data"
			return 1
		fi
		local text
		text="$(tesseract "$file" - -l "$ocr_lang" 2>/dev/null | sed -e 's/[[:space:]]*$//')"
		if [ -z "${text//[[:space:]]/}" ]; then
			note "No text found" "Nothing readable in that screenshot"
			return 1
		fi
		printf '%s' "$text" | wl-copy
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
mkdir -p "$dir"
stamp="$(date +%Y-%m-%d_%H-%M-%S)"
file="$dir/$stamp.png"
n=2
while [ -e "$file" ]; do file="$dir/${stamp}_$n.png"; n=$((n + 1)); done

geom=""
case "$mode" in
region)
	geom="$(slurp -d 2>/dev/null)" || exit 0 # Escape cancels quietly
	;;
window)
	geom="$(hyprctl activewindow -j | jq -r 'if .at then "\(.at[0]),\(.at[1]) \(.size[0])x\(.size[1])" else empty end')"
	[ -n "$geom" ] || { note "No window to capture"; exit 1; }
	;;
screen)
	geom="$(hyprctl monitors -j | jq -r '.[] | select(.focused) | "\(.x),\(.y) \((.width / .scale) | floor)x\((.height / .scale) | floor)"' \
		| head -n1)"
	;;
*)
	echo "usage: shot.sh [region|screen|window]" >&2
	exit 2
	;;
esac

if [ -n "$geom" ]; then
	grim -g "$geom" "$file" || { note "Screenshot failed"; exit 1; }
else
	grim "$file" || { note "Screenshot failed"; exit 1; }
fi
wl-copy --type image/png <"$file"

picked="$(notify-send -a Screenshot -i "$file" \
	-A annotate=Annotate -A ocr="Copy text" -A pin=Pin \
	"Screenshot copied" "Saved to ${file/#$HOME/\~}")"

[ -n "$picked" ] && act "$picked" "$file" "$geom"
exit 0
