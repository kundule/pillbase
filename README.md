<div align="center">

# Pillbase

**A Hyprland desktop to start from, then make your own.**
One hand-written Quickshell pill, live wallpapers, colours that follow the wallpaper everywhere.

Based on [**Ricelin**](https://github.com/Gakuseei/Ricelin) by [Gakuseei](https://github.com/Gakuseei).

![Ricelin desktop](assets/hero.png)
<sub>Screenshot from Ricelin, which Pillbase is built on.</sub>

</div>

## What it is

Pillbase is Gakuseei's Ricelin (a Hyprland setup with a single Quickshell "pill" that turns into media,
calendar, launcher, mixer, clipboard, network, settings and more) plus a pile of features built on top of
it. It is meant as a **base**: install it, keep what you like, change the rest. Everything is plain Lua,
QML, shell and Python in `configs/`, and the installer, updater and package recipes are in the open too.

## What Pillbase adds

**Live wallpapers that actually work**
- Wallpaper Engine scenes through a [patched linux-wallpaperengine](https://github.com/kundule/pillbase-wallpaperengine):
  scene scripts, puppets (animated characters), sound layers and music options, Wallpaper Engine presets,
  colour correction, zoom / pan / mirror, and per-wallpaper fixes. Big scenes start about 4x faster
  (Persona 5: 11 s to 3 s).
- Videos through mpvpaper. Per-wallpaper options, volume and mute live in Settings > Wallpaper > Live;
  wallpaper sound mutes itself while another app plays.
- **Steam Workshop tab**: browse, subscribe to and remove Wallpaper Engine items without the Windows app
  ([pillbase-steam](https://github.com/kundule/pillbase-steam)). Needs Steam and a copy of Wallpaper Engine.

<img src="assets/features/live.png" alt="Settings > Wallpaper > Live: wallpaper sound, volume, frame rate and per-wallpaper options" width="720">
<img src="assets/features/workshop.png" alt="Settings > Wallpaper > Workshop: search, sort, type and genre filters, and results from the Steam Workshop" width="720">

**OLED care**
- The pill can auto-hide into a thin line (windows grow into the space), shift by a few pixels over time,
  and cycle wallpapers from a pool you pick.

<img src="assets/features/oled.png" alt="Settings > Pill > Behaviour: auto-hide, hide delay, show line and pixel shift" width="720">
<img src="assets/features/cycling.png" alt="Settings > Wallpaper > Cycling: timer, per-monitor picks and the wallpaper pool" width="720">

**Weather that knows where you are**
- Set your town, paste coordinates, or paste a Google Maps / OpenStreetMap link (an "Open Google Maps"
  button helps you find the spot).
- Wallpapers with their own weather (Persona 5) can follow the live forecast.

<img src="assets/features/weather.png" alt="Settings > Weather: town, pick on a map, unit and forecast" width="720">

**Colours everywhere**
- OpenRGB lighting follows the wallpaper palette, with a fade.
- Zen Browser can follow the palette too: Settings > Appearance > Theme Zen Browser. It changes the next time Zen starts.
- Spotify follows it live through Spicetify and a pinned (reviewed, offline) copy of the Comfy theme.

**Dictation**
- Hold Right Alt (AltGr on UK and similar layouts), talk, let go: the words are pasted where you're
  typing and copied. Tap twice to keep listening hands-free. Fully offline.
- Whisper on the graphics card (Vulkan) or Parakeet on the processor, voice commands for new lines,
  lists, quotes and brackets, a word count and history in Settings > Dictation, and a tray icon.
- Settings > Dictation > Set up downloads the models (about 2 GB, or 760 MB processor-only).

<img src="assets/features/dictation.png" alt="Settings > Dictation: engine, microphone, key and word count" width="720">

**Answers from the pill**
- Bluetooth devices that ask for something while pairing (compare a number, type a PIN, type a code on the new
  keyboard) get their answer in the Bluetooth panel or Settings > Connections.
- Reply to a message in its notification, or later in the inbox, for apps that offer it (KDE Connect, Telegram).
  The toast waits while you type, `Enter` sends and `Escape` leaves.

**AI, if you want it**
- `Super` + `R` asks a local Ollama model about highlighted text or the screen, or has it open programs, find
  files, set timers and play music. Commands only run after your yes.
- `Super` + `Shift` + `T` translates an area of the screen, all on this computer. It needs an Ollama model that
  can see pictures, such as `gemma4:12b`; Settings > AI picks the language.
- Settings > AI turns Ask AI and dictation on or off. They start off on a fresh `--lite` install and on
  machines with 8 GB of RAM or less.

**Your fork, your updates**
- The in-app updater pulls from this repo, not upstream, and Settings > Updates has a **Get updates**
  switch to freeze an install exactly as it is.
- The same page updates the wallpaper engine and Workshop helper: it compares your version with the
  one on GitHub, downloads or rebuilds it in the background (Settings can close) and asks for your password
  to install.
- Personal settings (monitor layout, pill settings, OpenRGB profiles) stay out of the public repo. Keep
  them in your own private `pillbase-personal` repo and the installer restores them for you.

<img src="assets/features/updates.png" alt="Settings > Updates: Get updates switch, available update, engine and Workshop helper versions, and what's new" width="720">

## Install

> [!WARNING]
> Young installer, built on Ricelin's. Read `install.sh` first and keep backups. Arch and CachyOS get
> everything; Debian, Fedora, openSUSE and Gentoo get the shell without the Pillbase extras.

```sh
curl -fsSL https://raw.githubusercontent.com/kundule/pillbase/main/install.sh | bash
```

It detects your distro, installs git and python3 if needed, clones Pillbase into `~/.local/share/pillbase`
and starts the guided installer: packages, configs (anything it replaces is backed up first), then the
**Pillbase extras** step:

| Extra | What it does |
|---|---|
| Live wallpaper engine | off unless you pick it: the patched engine, ready-built (120 MB), or built here when that doesn't fit your system |
| Steam Workshop helper | off unless you pick it: builds and installs the Workshop helper |
| Spotify theming | Spicetify + pinned Comfy theme + live colours (pick Spotify and Spicetify in Optional apps) |
| Dictation | downloads the speech models and builds Whisper (processor-only under 8 GB of RAM) |
| Restore my settings | copies your private `pillbase-personal` repo in, if you have one |

Then start `Hyprland` from a TTY. Skip the wizard with flags:

```sh
curl -fsSL https://raw.githubusercontent.com/kundule/pillbase/main/install.sh | bash -s -- --quickstart
```

```
--quickstart  defaults, no questions
--engine      also the live wallpaper engine and Workshop helper (Arch)
--full        also the optional apps (OpenRGB, Steam, Spotify, Tailscale, dolphin, keepassxc, ...)
--lite        for older or low-memory PCs: AI features, window and pill blur and shadows off
              (Settings turns them back on). The default under 8 GB of RAM
--quick       the normal profile, also under 8 GB of RAM
--sddm        also the torii SDDM login theme
--no-extras   skip the Pillbase extras
--no-deps     skip packages, only deploy the configs
--dry-run     walk the whole flow and change nothing
```

Wallpaper Engine is optional: without it nothing of it shows, and Settings > Wallpaper > Live installs it
later or switches it off again. Anything that has to be compiled runs one job per free GB of memory, under
a hard limit, so a small PC gets slower builds instead of a crash. The configs are in place before the
long builds start.

## Build on it

- **Fork it.** Point the installer and updater at your fork: `PILLBASE_REPO=<your repo url>` for
  `install.sh` (the updater then follows it too, `PILLBASE_REMOTE` overrides that), `PILLBASE_PKG_BASE`
  for where the package repos live.
- **Keep your machine out of git.** `hypr/modules/monitors.lua` (written by Settings > Display),
  `hypr/hypridle.conf` and `fish/conf.d/local.fish` are per-machine and untracked; the repo ships
  `monitors-default.lua` as the fallback.
- **Personal repo.** Make a private `<you>/pillbase-personal` with `state/` (copied to
  `~/.local/state/`), `common/config/` and `hosts/<hostname>/config/` (copied to `~/.config/`). With
  `gh` signed in, the installer finds it on its own (or set `PILLBASE_PERSONAL`).
- **Hack on it live.** Clone the repo and symlink `~/.config/{hypr,quickshell,ghostty,fish,fastfetch}`
  to its `configs/` folders: every edit is then a git change, and the updater stays out of the way.
- Settings live in `~/.local/state/pillbase`. Installs from before the rename are moved over by themselves,
  with links left at the old `ricelin` names; the `ricelin` command still works too.

## Keybinds

| Key | Action |
|---|---|
| `Super` + `Return` | terminal |
| `Super` + `Space` | app launcher: `Tab` lists an app's own actions, such as a new private window. `/` or `Ctrl` + `F` searches files instead: `Enter` opens, `Ctrl` + `Enter` shows it in the file manager, `Ctrl` + `C` copies the path |
| `Super` + `Q` / `Super` + `Shift` + `Q` | close / kill window |
| `Super` + `V` | clipboard history: `Tab` shows a preview, `Ctrl` + `P` pins an entry, `Ctrl` + `X` deletes it, and the mouse drags it into an app |
| drag a file onto the pill | install it, set it as wallpaper, or send it to one of your other machines over Tailscale |
| `Super` + `C` | wallpaper picker |
| `Super` + `B` | shuffle wallpaper and retheme |
| `Super` + `E` | file manager (Nautilus) |
| `Super` + `W` | browser (Zen, from Flathub: change it in `hypr/modules/binds.lua`) |
| `Super` + `J` | flip the split |
| `Super` + `T` | toggle floating |
| `Super` + `L` | lock |
| `Super` + `Home` / `Super` + `Shift` + `Home` | rishot: screenshot a region or window / a monitor and annotate it |
| `Super` + `Ctrl` + `Home` / `Super` + `Ctrl` + `Shift` + `Home` | quick screenshot of a region or window / a monitor, then Copy text (OCR), Pin or Rename it |
| `Super` + `R` | Ask AI |
| `Super` + `Shift` + `T` | translate an area of the screen, with a local model that can see |
| `Right Alt` (hold) | dictation; tap twice to lock it on |

## Credits

- **Ricelin** by [Gakuseei](https://github.com/Gakuseei/Ricelin) (MIT): the shell, the installer and most of
  what you see. If you like the base, [support Gakuseei on Ko-fi](https://ko-fi.com/gakuseei).
- The lock screen, SDDM background and wallpapers are not Gakuseei's or mine: see
  [CREDITS](configs/sddm/themes/torii/CREDITS.md). The sound page started as a proposal by
  [@Seza007](https://github.com/Seza007); AutoEQ profiles come from [AutoEq](https://github.com/jaakkopasanen/AutoEq).
- [linux-wallpaperengine](https://github.com/Almamu/linux-wallpaperengine) by Almamu (GPL-3.0), patched.
- The Workshop helper is forked from [skwd-deck](https://github.com/liixini/skwd-deck) by liixini (MIT).
- Dictation is ported from [Lumen](https://github.com/aprameyansr/Lumen) by Aprameyan Srinivasa
  Raghavan (MIT, notice in `configs/hypr/scripts/dictate/LICENSE-lumen`), running
  [whisper.cpp](https://github.com/ggml-org/whisper.cpp) and [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)
  with NVIDIA's Parakeet model.
- [Comfy](https://github.com/Comfy-Themes/Spicetify) (WTFPL) and
  [spicetify-visualizer](https://github.com/Konsl/spicetify-visualizer) (MIT), pinned copies in `extras/spicetify`.

MIT licensed, like Ricelin: see [LICENSE](LICENSE).
