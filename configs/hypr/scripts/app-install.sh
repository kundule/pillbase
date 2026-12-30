#!/usr/bin/env bash
#
# Drop-installer for the pill launcher. Extends the AppImage handler to every
# file type the pill accepts as a drop: native packages, flatpakref, userland
# archives (the Depot path), fonts and wallpapers. It sources appimage-install.sh
# to reuse the registry, slug, icon and desktop-writing helpers, and answers the
# launcher on one tab-separated line prefixed with the kind so the pill can toast
# the right thing.
#
# Usage:
#   app-install.sh install <file>   -> prints "<kind>\t<name>\t<action>"  (kind = app|native|font|wallpaper)
#   app-install.sh install-unsigned <file.rpm>   -> the same after a yes, for a package nobody vouches for
#   app-install.sh remove  <slug>
#   app-install.sh rename  <slug> <new name>
#
# A failure the user can do something about prints "why\t<reason>". An .rpm without a known signature prints
# "unsigned\t<reason>" and isn't installed: the pill asks (DropFace.qml) and comes back with install-unsigned.
#
set -euo pipefail

. "$(dirname "$0")/appimage-install.sh"

# A new version is copied beside the old one and swapped in at the end; a failure on the way puts the old one back.
_staging="" _aside="" _dest=""
cleanup() {
	local d
	[ -z "$_aside" ] || [ ! -d "$_aside" ] || [ -e "$_dest" ] || mv -T "$_aside" "$_dest" || _staging=""
	for d in "$_tmpdir" "$_staging"; do
		[ -d "$d" ] || continue
		chmod -R u+rwX "$d" 2>/dev/null || true # archives can hold read-only folders
		rm -rf "$d" || true
	done
}

# A failure with a reason for the pill to show.
refuse() { printf 'why\t%s\n' "$1"; die "$1"; }

# Whether an .rpm is signed by a key this system knows: ok, unsigned, nokey or damaged. rpmkeys' exit code doesn't say:
# before rpm 6 an unsigned package passes.
rpm_signature() {
	local out
	out="$(LC_ALL=C rpmkeys --checksig --verbose "$1" 2>/dev/null | grep '^ ' || true)"
	if grep -q ': BAD' <<<"$out" || ! grep -qi 'digest: OK' <<<"$out"; then echo damaged
	elif grep -qiE 'signature.*: (NOKEY|NOTTRUSTED)' <<<"$out"; then echo nokey
	elif grep -qi 'signature.*: OK' <<<"$out"; then echo ok
	else echo unsigned; fi
}

# dnf doesn't check the signature of a file by default and zypper does, so both are told what to do.
install_rpm() {
	local src="$1" anyway="$2" sig reason="" check=1 allow=()
	command -v rpmkeys >/dev/null 2>&1 || refuse "Can't check its signature: rpm is missing"
	sig="$(rpm_signature "$src")"
	case "$sig" in
		damaged) refuse "The file is damaged or was changed" ;;
		unsigned) reason="Not signed, so its maker is unknown" ;;
		nokey)
			reason="Signed with a key this system lacks"
			# zypper could only take it with every check off, for the packages it pulls in too
			command -v dnf >/dev/null 2>&1 || refuse "$reason. Import its maker's key first"
			;;
	esac
	if [ -n "$reason" ]; then
		[ "$anyway" = yes ] || { printf 'unsigned\t%s\n' "$reason"; die "$reason"; }
		check=0
		allow=(--allow-unsigned-rpm)
	fi
	if command -v dnf >/dev/null 2>&1; then
		pkexec dnf install -y --setopt=localpkg_gpgcheck="$check" "$src"
	else
		pkexec zypper --non-interactive install "${allow[@]}" "$src"
	fi
}

# Locate the first executable ELF in an extracted tree, ignoring shared-lib dirs,
# preferring one under a bin/ dir and otherwise the largest. Empty when the tree
# holds no binary (source-only tarballs fail honestly on that).
find_app_binary() {
	local tree="$1" f magic sz best="" bestsz=0 binmatch=""
	while IFS= read -r f; do
		case "$f" in */lib/* | */lib64/* | */libexec/*) continue ;; esac
		magic="$(head -c4 "$f" 2>/dev/null | od -An -tx1 | tr -d ' \n')"
		[ "$magic" = "7f454c46" ] || continue
		[ -n "$binmatch" ] || case "$f" in */bin/*) binmatch="$f" ;; esac
		sz="$(stat -c%s "$f" 2>/dev/null || echo 0)"
		if [ "$sz" -gt "$bestsz" ]; then bestsz="$sz"; best="$f"; fi
	done < <(find "$tree" -type f -perm -u+x 2>/dev/null)
	[ -n "$binmatch" ] && { printf '%s\n' "$binmatch"; return 0; }
	[ -n "$best" ] && printf '%s\n' "$best"
	return 0
}

# The Depot-style path: unpack an archive into a self-contained ~/Applications
# tree, resolve the app binary out of its .desktop (or by scanning for an ELF),
# and write a launcher entry pointing at that binary.
extract_install() {
	local src="$1" base stem tmp tree pkg=bsdtar
	if ! command -v bsdtar >/dev/null 2>&1; then
		if command -v pacman >/dev/null 2>&1; then pkg=libarchive
		elif command -v apt-get >/dev/null 2>&1; then pkg=libarchive-tools; fi
		refuse "Unpacking needs bsdtar: install the package $pkg"
	fi
	base="$(one_line "$(basename "$src")")"

	# Strip the archive suffix before slugging, else ".tar.gz" leaks into the
	# slug as name tokens ("krita-tar-gz").
	stem="$base"
	case "$(printf '%s' "$stem" | tr '[:upper:]' '[:lower:]')" in
		*.tar.gz | *.tar.xz | *.tar.bz2 | *.tar.zst) stem="${stem%.*}"; stem="${stem%.*}" ;;
		*.tgz | *.txz | *.tbz2 | *.zip | *.deb | *.rpm) stem="${stem%.*}" ;;
	esac

	_tmpdir="$(mktemp -d)"
	tmp="$_tmpdir/unpacked"
	mkdir "$tmp"

	# bsdtar reads tar, zip, rpm and the deb ar wrapper alike.
	bsdtar -xf "$src" -C "$tmp"

	tree="$tmp"
	case "$(printf '%s' "$base" | tr '[:upper:]' '[:lower:]')" in
		*.deb)
			# The payload of a .deb lives inside its data.tar.*; unwrap that one
			# member and treat it as the tree. Its folder is outside the unpacked files:
			# a link of the same name in the .deb would send the payload anywhere.
			local datatar sub
			datatar="$(find "$tmp" -maxdepth 1 -type f -name 'data.tar.*' | head -1)"
			[ -n "$datatar" ] || die "no data.tar in $base"
			sub="$_tmpdir/data"
			mkdir "$sub"
			bsdtar -xf "$datatar" -C "$sub"
			tree="$sub"
			;;
	esac

	# Collapse a lone top-level wrapper dir, the usual shape of release tarballs.
	local entries
	entries="$(find "$tree" -mindepth 1 -maxdepth 1)"
	if [ "$(printf '%s\n' "$entries" | grep -c .)" = "1" ] && [ -d "$entries" ] && [ ! -L "$entries" ]; then
		tree="$entries"
	fi

	local df=""
	df="$(find "$tree" -path '*usr/share/applications*' -name '*.desktop' 2>/dev/null | head -1)"
	[ -n "$df" ] || df="$(find "$tree" -path '*share/applications*' -name '*.desktop' 2>/dev/null | head -1)"
	[ -n "$df" ] || df="$(find "$tree" -name '*.desktop' 2>/dev/null | head -1)"

	local dname="" iconname="" categories="" wmclass="" exec_line=""
	if [ -n "$df" ]; then
		dname="$(grep -m1 '^Name=' "$df" | cut -d= -f2- || true)"
		iconname="$(grep -m1 '^Icon=' "$df" | cut -d= -f2- || true)"
		categories="$(grep -m1 '^Categories=' "$df" | cut -d= -f2- || true)"
		wmclass="$(grep -m1 '^StartupWMClass=' "$df" | cut -d= -f2- || true)"
		exec_line="$(grep -m1 '^Exec=' "$df" | cut -d= -f2- || true)"
		dname="$(one_line "$dname")"
	fi

	local bin="" execbin execargs=""
	if [ -n "$exec_line" ]; then
		execbin="${exec_line%% *}"
		execbin="${execbin##*/}"
		execbin="${execbin%\"}"
		execbin="${execbin#\"}"
		case "$exec_line" in *" "*) execargs="${exec_line#* }" ;; esac
		# A bare name match is not enough: VS Code ships a bash-completion FILE
		# also called "code". Only an ELF (or executable script) may win, ELF first.
		local cand magic script=""
		if [ -n "$execbin" ]; then
			while IFS= read -r cand; do
				magic="$(head -c4 "$cand" 2>/dev/null | od -An -tx1 | tr -d ' \n')"
				if [ "$magic" = "7f454c46" ]; then bin="$cand"; break; fi
				[ -n "$script" ] || { [ -x "$cand" ] && [ "$(head -c2 "$cand" 2>/dev/null)" = "#!" ] && script="$cand"; }
			done < <(find "$tree" -type f -name "$execbin" 2>/dev/null)
			[ -n "$bin" ] || bin="$script"
		fi
	fi
	[ -n "$bin" ] || bin="$(find_app_binary "$tree")"
	[ -n "$bin" ] || die "no app inside $base"

	local slug name action dest="" appid
	slug="$(slugify "$stem")"
	name="${dname:-$(prettify "$stem")}"
	appid="${wmclass:-${name:-$slug}}"

	# Same identity rule as install_appimage: a matching appId replaces the old
	# install, a different app that happens to slugify the same gets its own
	# numbered key instead of clobbering the stranger's entry.
	local prevPath="" prevId=""
	prevPath="$(jq -r --arg s "$slug" '.[$s].appimagePath // empty' "$registry")"
	if [ -z "$prevPath" ]; then
		action="new"
	else
		prevId="$(jq -r --arg s "$slug" '.[$s].appId // empty' "$registry")"
		if [ -z "$prevId" ] || [ "$prevId" = "$appid" ]; then
			action="updated"
			# The old version's own folder is replaced; an old AppImage goes at the end.
			if [ -d "$prevPath" ] && [ ! -L "$prevPath" ] && [ "$(dirname "$prevPath")" -ef "$apps_dir" ]; then
				dest="$prevPath"
			fi
		else
			local n=2
			while [ -n "$(jq -r --arg s "$slug-$n" '.[$s].appimagePath // empty' "$registry")" ]; do
				n=$((n + 1))
			done
			slug="$slug-$n"
			action="new"
		fi
	fi
	# Anything else in ~/Applications by that name is the user's own: take a free one.
	if [ -z "$dest" ]; then
		local free=2
		dest="$apps_dir/$slug"
		while [ -e "$dest" ] || [ -L "$dest" ]; do
			dest="$apps_dir/$slug-$free"
			free=$((free + 1))
		done
	fi

	local relbin binpath
	relbin="${bin#"$tree"/}"
	binpath="$dest/$relbin"
	_dest="$dest"
	_staging="$(mktemp -d "$apps_dir/.installing.XXXXXX")"
	mkdir "$_staging/new"
	cp -a "$tree"/. "$_staging/new"/
	chmod +x "$_staging/new/$relbin"
	chmod u+rwx "$_staging/new" # a read-only folder can't be moved
	if [ -d "$dest" ]; then
		chmod u+rwx "$dest"
		_aside="$_staging/old"
		mv -T "$dest" "$_aside"
	fi
	mv -T "$_staging/new" "$dest"
	if [ -n "$prevPath" ] && [ "$action" = "updated" ] && [ ! "$prevPath" -ef "$dest" ] && [ ! -d "$prevPath" ]; then
		rm -f "$prevPath"
	fi

	install_icon "$dest" "$iconname" "$slug"
	local icon_path="$icon_dir/$slug.png"
	[ -f "$icon_path" ] || { icon_path="$icon_dir/$slug.svg"; [ -f "$icon_path" ] || icon_path=""; }

	local df_out="$desktop_dir/pillbase-$slug.desktop"
	{
		echo "[Desktop Entry]"
		echo "Type=Application"
		echo "Name=$name"
		if [ -n "$execargs" ]; then
			echo "Exec=\"$binpath\" $execargs"
		else
			echo "Exec=\"$binpath\" %U"
		fi
		[ -n "$icon_path" ] && echo "Icon=$icon_path"
		[ -n "$categories" ] && echo "Categories=$categories"
		[ -n "$wmclass" ] && echo "StartupWMClass=$wmclass"
		echo "Terminal=false"
		echo "X-Pillbase-AppImage=true"
	} >"$df_out"

	reg_set "$slug" "$name" "$dest" "$icon_path" "$df_out" "$appid"
	update-desktop-database "$desktop_dir" 2>/dev/null || true

	printf 'app\t%s\t%s\n' "$name" "$action"
}

install_font() {
	local src="$1" base="$2" fonts name dest action
	fonts="$data_home/fonts"
	mkdir -p "$fonts"
	name="${base%.*}"
	dest="$fonts/$base"
	[ -f "$dest" ] && action="updated" || action="new"
	cp -f "$src" "$dest"
	fc-cache -f "$fonts" >/dev/null 2>&1 || true
	printf 'font\t%s\t%s\t%s\n' "$name" "$action" "$dest"
}

install_wallpaper() {
	local src="$1" base="$2" name wpdir dest
	name="${base%.*}"
	wpdir="$(jq -r '.wallpaperDir // ""' "${XDG_STATE_HOME:-$HOME/.local/state}/pillbase/flags.json" 2>/dev/null || echo "")"
	[ -n "$wpdir" ] || wpdir="$(cat "${XDG_STATE_HOME:-$HOME/.local/state}/pillbase-wallpaper-dir" 2>/dev/null || true)"
	[ -n "$wpdir" ] || wpdir="$HOME/Pillbase/wallpapers"
	mkdir -p "$wpdir"
	case "$(printf '%s' "$base" | tr '[:upper:]' '[:lower:]')" in
		*.webp) dest="$wpdir/$name.png"; magick "$src" "$dest" ;;
		*) dest="$wpdir/$base"; cp -f "$src" "$dest" ;;
	esac
	bash "$(dirname "$0")/wallpaper.sh" set "$dest"
	printf 'wallpaper\t%s\t%s\n' "$name" "set"
}

app_install() {
	local src="$1"
	[ -n "$src" ] || die "usage: app-install.sh install <file>"
	[ -f "$src" ] || die "no such file: $src"
	local base low
	base="$(one_line "$(basename "$src")")"
	low="$(printf '%s' "$base" | tr '[:upper:]' '[:lower:]')"
	case "$low" in
		*.appimage)
			# Run in this shell (not $(...)): a command substitution would strand
			# install_appimage's _tmpdir in a subshell the EXIT trap never cleans.
			local out line
			out="$(mktemp)"
			install_appimage "$src" >"$out"
			line="$(cat "$out")"
			rm -f "$out"
			printf 'app\t%s\t%s\n' "$(printf '%s' "$line" | cut -f2)" "$(printf '%s' "$line" | cut -f3)"
			;;
		*.pkg.tar.zst | *.pkg.tar.xz | *.pkg.tar.gz | *.pkg.tar.bz2)
			command -v pacman >/dev/null 2>&1 || die "unsupported here"
			pkexec pacman -U --noconfirm "$src"
			printf 'native\t%s\t%s\n' "$(prettify "$base")" "new"
			;;
		*.deb)
			if command -v apt-get >/dev/null 2>&1; then
				pkexec apt-get install -y "$src"
				printf 'native\t%s\t%s\n' "$(prettify "$base")" "new"
			else
				extract_install "$src"
			fi
			;;
		*.rpm)
			if command -v dnf >/dev/null 2>&1 || command -v zypper >/dev/null 2>&1; then
				install_rpm "$src" "${2:-no}"
				printf 'native\t%s\t%s\n' "$(prettify "$base")" "new"
			else
				extract_install "$src"
			fi
			;;
		*.flatpakref)
			command -v flatpak >/dev/null 2>&1 || die "unsupported here"
			flatpak install --user -y --noninteractive "$src"
			printf 'native\t%s\t%s\n' "$(prettify "$base")" "new"
			;;
		*.tar.gz | *.tgz | *.tar.xz | *.txz | *.tar.bz2 | *.tbz2 | *.tar.zst | *.zip)
			extract_install "$src"
			;;
		*.ttf | *.otf)
			install_font "$src" "$base"
			;;
		*.png | *.jpg | *.jpeg | *.webp)
			install_wallpaper "$src" "$base"
			;;
		*)
			die "unsupported: $base"
			;;
	esac
}

cmd="${1:-}"
case "$cmd" in
	install) app_install "${2:-}" ;;
	install-unsigned) app_install "${2:-}" yes ;;
	remove) remove_appimage "${2:-}" ;;
	rename) rename_appimage "${2:-}" "${3:-}" ;;
	*) die "usage: app-install.sh install|install-unsigned|remove|rename ..." ;;
esac
