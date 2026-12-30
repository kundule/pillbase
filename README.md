<div align="center">

# Pillbase

**A Hyprland desktop built around one pill at the top of the screen.**

It is your clock, launcher, media player, mixer, inbox and settings, and it takes its colours from your wallpaper.

[Features](#features) · [Install](#install) · [Keys](#keys) · [Good to know](#good-to-know) · [Credits](#credits)

![The Pillbase desktop: the pill open on weather and calendar, a terminal and a file manager, all in the colours of the wallpaper](assets/hero.jpg)

</div>

Pillbase is a fork of [**Ricelin**](https://github.com/Gakuseei/Ricelin) by [Gakuseei](https://github.com/Gakuseei), who
made the shell, the installer and most of what you see. Pillbase adds live wallpapers, dictation, local AI, display and
connection settings, OLED care and much more on top. It is meant as a base: install it, keep what you like and change
the rest. Features marked ✦ were added or extended by Pillbase.

## Features

### One pill, many panels

![The pill opened with the mouse: workspaces, clock, weather and shortcuts to its panels](assets/features/hover.jpg)

Rest the mouse on the pill for shortcuts, or open a panel with a key. You choose what it shows and in which order.

<table>
<tr>
<td width="50%"><img src="assets/features/launcher-files.jpg" alt="The launcher searching for files named holiday"><br>
<b>Launcher</b>: apps, a calculator, an app's own actions ✦ and your files ✦</td>
<td width="50%"><img src="assets/features/clipboard.jpg" alt="Clipboard history with a pinned entry and an image preview"><br>
<b>Clipboard</b>: previews, pins and drag into an app ✦. Search also finds words inside images ✦</td>
</tr>
<tr>
<td><img src="assets/features/media.jpg" alt="The media panel with cover art and playback buttons"><br>
<b>Media</b>: cover art and controls, with synced lyrics in the pill if you switch them on ✦</td>
<td><img src="assets/features/reply.jpg" alt="A chat notification with a reply being typed"><br>
<b>Notifications</b>: an inbox grouped by app, and replies right in the message ✦</td>
</tr>
<tr>
<td><img src="assets/features/sound.jpg" alt="The sound panel with a ten band equaliser"><br>
<b>Sound</b>: a 10-band equaliser, headphone profiles, volume per app and microphone noise filter</td>
<td><img src="assets/features/capture.jpg" alt="The capture panel with screenshot, translate and recording buttons"><br>
<b>Capture</b>: screenshots, screen recording and on-screen translation ✦ in one place</td>
</tr>
</table>

There is also a calendar with weather and your own events, a system monitor, a game mode, and a workspace map ✦ that shows
every window where it is:

![The workspace map with three workspaces and their windows](assets/features/workspace-map.jpg)

- **Drop a file on the pill** to install an app or a font, set a wallpaper, or send it to another of your machines ✦.
- **Sharing your screen** ✦: click the window, screen or workspace you want to share, or drag out an area.
- **OLED care** ✦: the pill can hide into a thin line and moves by a few pixels now and then. Hold `Super` to bring it back.
- **Private, stash and minimised spaces** keep windows out of sight until you need them.

### Colours from your wallpaper

![The same desktop on three wallpapers, each with its own colours](assets/retheme.jpg)

Terminal, window borders, RGB lighting (OpenRGB) ✦ and Spotify ✦ follow the wallpaper from the start. Set **Settings >
Appearance > Palette** to **Dynamic**, as in these pictures, and the pill, lock screen and GTK apps follow too. Zen Browser
has its own switch on the same page ✦.

### Wallpapers, still and live

![The wallpaper picker, a strip of pictures](assets/features/wallpaper-picker.jpg)

- Pictures and videos, with a different one on each monitor and an online search built in.
- **Wallpaper Engine scenes** ✦ through a [patched engine](https://github.com/kundule/pillbase-wallpaperengine): animated
  characters, scene scripts, music, and each wallpaper's own options. They pause when windows cover them.
- **Steam Workshop** ✦ inside Settings: search, filter, subscribe and remove.
- **Cycling** ✦: a new wallpaper every so often, from a pool you pick.

<table>
<tr>
<td width="50%"><img src="assets/features/settings-wallpaper.jpg" alt="Settings, Wallpaper, Cycling, with a pool of five paintings"></td>
<td width="50%"><img src="assets/features/workshop.png" alt="Settings, Wallpaper, Workshop, with filters and search results"></td>
</tr>
</table>

### Settings for everything

<table>
<tr>
<td width="50%"><img src="assets/features/settings-pill.jpg" alt="Settings, Pill: choosing what the pill shows"></td>
<td width="50%"><img src="assets/features/settings-connections.jpg" alt="Settings, Connections, Tailscale: machines, sending files and exit nodes"></td>
</tr>
</table>

- **Displays**: arrange monitors, resolution, refresh rate and scale, plus HDR, 10-bit colour, VRR, rotation and mirroring ✦.
- **Connections** ✦: Wi-Fi, wired, Bluetooth (with pairing codes) and Tailscale, with exit nodes and file sending.
- **Keybinds**: every shortcut, searchable and editable.
- Windows, animation, input, idle and lock, notifications, night light, users ✦ and saved looks.

### Dictation and local AI ✦

Both run on your own computer, and both can stay off.

- **Dictation**: hold `Right Alt`, talk, let go, and the words land where you type. It works offline, takes voice commands
  for new lines and punctuation, and you can teach it names and words. Switch it on in **Settings > Dictation**; the speech
  models are about 2 GB, or 760 MB for the processor-only one.
- **Ask AI** (`Super` + `R`): fix, rewrite, shorten, explain or translate highlighted text, ask about your screen, or have it
  open apps, find files and set timers. Commands only run after your yes. It needs [Ollama](https://ollama.com) and a model,
  which you install yourself.
- **Translate the screen** (`Super` + `Shift` + `T`): pick an area and read it in your language. Needs a model that can see.

### Login screen

![The torii login screen: a snowy night with a red gate, after a woodblock print by Hiroshige](assets/features/login.jpg)

An optional login theme, with falling snow over a print by Hiroshige ✦, and a matching boot menu.

## Install

> [!WARNING]
> The installer is young. Read [`install.sh`](install.sh) first and keep backups.

```sh
curl -fsSL https://raw.githubusercontent.com/kundule/pillbase/main/install.sh | bash
```

A guided installer asks what you want, installs the packages, backs up any config it replaces, and offers the extras. Then
start `Hyprland` from a TTY or pick it at login.

| | Arch, CachyOS and relatives | Debian/Ubuntu, Fedora, openSUSE, Gentoo |
|---|---|---|
| The desktop | yes | yes, but far less tested |
| Dictation, restoring your settings | yes | yes |
| Wallpaper Engine scenes, Workshop, Spotify colours | yes | no |

You need Hyprland 0.55 or newer. Wallpaper Engine scenes also need an x86-64 computer and
[Wallpaper Engine](https://store.steampowered.com/app/431960/) in your Steam library.

<details>
<summary><b>Installer options</b></summary>

Add them after `bash -s --`, for example:

```sh
curl -fsSL https://raw.githubusercontent.com/kundule/pillbase/main/install.sh | bash -s -- --quickstart
```

| Option | |
|---|---|
| `--quickstart` | use the defaults and ask nothing |
| `--engine` | also the wallpaper engine and Workshop helper (Arch) |
| `--full` | also the optional apps, such as OpenRGB, Steam, Spotify and Tailscale |
| `--lite` | for older PCs: AI features, blur and shadows off. The default under 8 GB of memory |
| `--quick` | the normal set, also under 8 GB of memory |
| `--sddm` | also the login theme |
| `--brave` | also Brave, following the GTK theme |
| `--no-extras`, `--no-deps` | skip the extras, or all packages |
| `--dry-run` | show every step and change nothing |
| `--reinstall`, `--uninstall` | start over, or remove Pillbase and put your backups back |

Only `--quickstart` skips the questions; the others choose answers for you beforehand.

**The extras**

| Extra | |
|---|---|
| Live wallpaper engine | ready-built (about 110 MB), or built on your computer when that doesn't fit your system |
| Workshop helper | built on your computer |
| Spotify colours | Spicetify with the Comfy theme and a visualiser |
| Dictation | the speech models and Whisper |
| Restore my settings | from your own private `pillbase-personal` repo |

</details>

## Keys

| Key | |
|---|---|
| `Super` + `Space` | launcher. `Tab` shows an app's actions, `/` searches files |
| `Super` + `Return` | terminal |
| `Super` + `Q` | close window |
| `Super` + `V` | clipboard |
| `Super` + `Tab` | workspace map |
| `Super` + `C` / `Super` + `B` | pick a wallpaper / surprise me |
| `Super` + `Home` | screenshot and annotate |
| `Super` + `I` | settings |
| `Super` + `L` | lock |

<details>
<summary><b>All the others</b></summary>

| Key | |
|---|---|
| `Super` + `1` to `0` | go to a workspace; with `Shift`, send the window there |
| `Super` + `Left` / `Right`, or the wheel | previous / next workspace |
| `Super` + left / right mouse button | move / resize a window |
| `Super` + `F` / `T` / `J` | fullscreen / floating / flip the split |
| `Super` + `Shift` + `Q` | kill window |
| `Super` + `M` | minimise or restore; with `Shift`, show the minimised ones |
| `Super` + `S` / `P` / `A` | stash / private / Discord space; with `Shift`, send the window there |
| `Super` + `E` / `W` | files (Nautilus) / browser (Zen, which you install yourself) |
| `Super` + `R` | Ask AI |
| `Super` + `Shift` + `T` | translate an area of the screen |
| `Right Alt` (hold) | dictation; tap twice to keep it listening |
| `Super` + `Shift` + `Home` | screenshot a monitor and annotate |
| `Super` + `Ctrl` + `Home` | quick screenshot, then copy its text, pin or rename it. With `Shift`, a whole monitor |
| `Super` + `D` | record the screen |
| `Super` + `Shift` + `C` | colour picker |
| `Super` + `G` | game mode |
| `Super` + `Shift` + `I` | keep awake |
| `Super` + `Shift` + `L` | power menu |
| `Super` (hold) | show a hidden pill |

In the clipboard, `Tab` shows a preview, `Ctrl` + `P` pins and `Ctrl` + `X` deletes. In file search, `Ctrl` + `Enter` opens the
folder and `Ctrl` + `C` copies the path.

</details>

## Good to know

**What goes online.** Weather comes from Open-Meteo and finds your rough location by IP address until you set a town. Lyrics,
wallpaper search and place names are looked up when you use them. Ask AI answers locally, but its web search uses Exa, and
its Claude button sends that question, with the text or picture it is about, to Anthropic. Claude Code also keeps those chats
on your computer in `~/.claude/projects`, for 30 days by default (`cleanupPeriodDays` in its settings).

**Spotify colours** keep a debug port open on your own computer (`localhost:9222`) while Spotify runs.

**Updates** come from this repo and only install when you say so. Settings > Updates can switch them off, and `pillbase doctor`
checks the desktop after a system update on Arch.

## Make it yours

Everything is plain Lua, QML, shell and Python in [`configs/`](configs).

- **Work on it live**: clone the repo and link `~/.config/{hypr,quickshell,ghostty,fish,fastfetch}` to its `configs/` folders.
- **Fork it**: set `PILLBASE_REPO` to your repo for `install.sh`, and `PILLBASE_PKG_BASE` and `PILLBASE_RAW_BASE` if you host
  the wallpaper packages too.
- **Keep personal things out of git**: monitor layout, idle times and `fish/conf.d/local.fish` are not tracked. Settings >
  Updates can save your pill settings, looks and monitor layout to a private `pillbase-personal` repo.

## Credits

Pillbase stands on other people's work. Thank you to all of them.

**Built on**

- [**Ricelin**](https://github.com/Gakuseei/Ricelin) by [Gakuseei](https://github.com/Gakuseei) (MIT): the shell, the
  installer and most of what you see. If you like the base, [support Gakuseei on Ko-fi](https://ko-fi.com/gakuseei).
  The sound page started as a proposal by [@Seza007](https://github.com/Seza007).
- [**linux-wallpaperengine**](https://github.com/Almamu/linux-wallpaperengine) by Almamu and contributors (GPL-3.0): the
  live wallpaper engine, [patched for Pillbase](https://github.com/kundule/pillbase-wallpaperengine).
- [**Lumen**](https://github.com/aprameyansr/Lumen) by Aprameyan Srinivasa Raghavan (MIT): dictation, and how the palette
  maps onto Spotify.
- [**skwd-deck**](https://github.com/liixini/skwd-deck) by liixini (MIT): the
  [Workshop helper](https://github.com/kundule/pillbase-steam) is a fork of its `skwd-steam`.

**Included here**

- Icons: [Tabler Icons](https://github.com/tabler/tabler-icons) by Paweł Kuna (MIT).
- Spotify: the [Comfy](https://github.com/Comfy-Themes/Spicetify) theme (WTFPL, changed for Pillbase) and
  [spicetify-visualizer](https://github.com/Konsl/spicetify-visualizer) by Konsl (MIT), which uses
  [FastNoiseLite](https://github.com/Auburn/FastNoiseLite) by Jordan Peck (MIT).
- Boot menu fonts: [Cormorant](https://github.com/CatharsisFonts/Cormorant) and
  [Noto CJK](https://github.com/notofonts/noto-cjk) (both OFL-1.1).
- Art: paintings and prints by Church, Cole, Hiroshige, Hokusai, Inness and Monet, released as CC0 by the
  [Cleveland Museum of Art](https://www.clevelandart.org/open-access). Links are in [WALLPAPERS.md](WALLPAPERS.md) and the
  [login theme's credits](configs/sddm/themes/torii/CREDITS.md). The login layout is inspired by
  [qylock](https://github.com/Darkkal44/qylock).

**Downloaded when you use them**

- Dictation: [whisper.cpp](https://github.com/ggml-org/whisper.cpp) (MIT) with OpenAI's
  [Whisper](https://github.com/openai/whisper) model, [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) (Apache-2.0) with
  NVIDIA's [Parakeet TDT 0.6B v2](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2)
  ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)), and the
  [google-10000-english](https://github.com/first20hours/google-10000-english) word list (personal and research use).
- [rishot](https://github.com/Gakuseei/rishot) by Gakuseei (MIT), [AutoEq](https://github.com/jaakkopasanen/AutoEq) headphone
  profiles by Jaakko Pasanen (MIT) and [nvibrant](https://github.com/Tremeschin/nvibrant) by Tremeschin (MIT).
- Weather from [Open-Meteo](https://open-meteo.com), place names from
  [OpenStreetMap](https://www.openstreetmap.org/copyright) contributors, lyrics from [LRCLIB](https://lrclib.net).

**Runs on** [Hyprland](https://github.com/hyprwm/Hyprland), [Quickshell](https://quickshell.org),
[matugen](https://github.com/InioX/matugen), [swww](https://github.com/LGFae/swww),
[mpvpaper](https://github.com/GhostNaN/mpvpaper), [cava](https://github.com/karlstav/cava),
[cliphist](https://github.com/sentriz/cliphist), [Ghostty](https://github.com/ghostty-org/ghostty),
[gpu-screen-recorder](https://git.dec05eba.com/gpu-screen-recorder), [Tesseract](https://github.com/tesseract-ocr/tesseract),
[Ollama](https://github.com/ollama/ollama), [OpenRGB](https://gitlab.com/CalcProgrammer1/OpenRGB) and
[Spicetify](https://github.com/spicetify/cli).

Pillbase's own code is MIT licensed, like Ricelin: see [LICENSE](LICENSE). The licences of the included parts are in
[THIRD-PARTY-LICENSES.md](THIRD-PARTY-LICENSES.md). Not affiliated with Wallpaper Engine, Valve or Spotify.
