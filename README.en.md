# toca

[Português](README.md) · **English** · [Español](README.es.md)

A **native** [Stoat](https://stoat.chat) client for Linux: chat, voice, camera and screen
sharing in a window drawn as a terminal grid.

The idea is a light client you can use entirely from the keyboard without leaving the mouse
out: every button shows the key that does the same thing. The look is yours — colors,
borders, symbols, font and layout change **inside** the app, with a live preview. And
whatever comes from the network is treated as hostile: media is only decoded in isolated
processes.

The interface speaks Portuguese, English and Spanish. It is about 36 thousand lines of Zig,
in a 4 MB binary that uses around 45 MB of RAM.

![The toca window: servers, channels, chat and members](docs/img/toca-en.png)

## How it works

toca uses no interface toolkit. It keeps a **grid of cells** (character, color, style), like
a terminal, and draws it with SDL2: borders and blocks are drawn by hand so they stay
continuous in any font, glyphs come from FreeType and live in a texture atlas, and images go
in a layer on top. When idle, it hardly redraws at all.

Each slow job has its own thread, and none of them touches the screen state:

```
 Bonfire (event WebSocket)     ─┐
 worker (REST, uploads)         ├─► event queue ─► main thread ─► store ─► grid ─► SDL2
 voice (LiveKit, WebRTC, Opus) ─┘                  (keyboard, mouse)
 isolated helpers (image, video) ◄─ pipe ─► thumbnails and frames, already decoded
```

Each event carries its own memory; the main thread copies what matters into the **store**
(the Stoat state: users, channels, messages…) and throws the rest away.

| where | what it does |
|---|---|
| `src/app.zig` | state, main loop, keyboard, mouse and actions |
| `src/store.zig` | cache of what came from the server; applies the events |
| `src/worker.zig`, `src/net/` | REST, WebSocket, events and protocol types |
| `src/ui/` | grid, drawing, font, markdown and every screen |
| `src/i18n.zig`, `src/i18n/` | languages: the Portuguese text is the translation key |
| `src/theme/` | colors, theme model, presets, import and export |
| `src/voice/` | signaling, audio, video and level meter |
| `src/media/` | cache and isolated decoding of images and video |
| `src/capture/` | screen (portal/PipeWire or X11) and webcam (V4L2) |

Code comments are in Portuguese.

## Features

**Chat**
- login with e-mail/password and 2FA (TOTP or recovery code); session saved as `0600`
- servers, categories, text and voice channels, DMs, groups and saved notes
- infinite-scroll history, grouped messages, replies, editing, deleting, reactions (unicode
  and server emoji; click one to add or remove yours, `+` picks another; the ones a bot leaves
  ready show up even at zero), attachments (sending and opening), embeds
- Stoat markdown in messages, embeds and profile bios: **bold**, *italic*, `code`, ``` blocks,
  quotes (nested), ~~strikethrough~~, ||spoiler|| (`s` reveals), headings (`#`…`######` and
  underlined), lists, horizontal rule, **tables**, `<t:…>` dates in the local time zone
  (formats t T d D f F R), `<url>`, `$$formula$$` (raw), user/channel/role mentions, links
- role colors — including **gradients** (`linear-gradient(...)`, drawn with one color per
  character) — on names, role mentions and the member list; nicknames, masquerade, bots,
  typing indicator, unreads and mention counter, status (online/idle/busy/focus/invisible)
- edit your own profile (display name, bio, avatar) and manage sessions
- friends (requests, accept, decline, undo), block/unblock (also in the member menu) and
  create a group with friends; received requests count in the Messages badge
- message search and pinned messages; moderators (manage messages) can also delete other
  people's messages with `d`
- **new messages** divider before the first unread one when opening the channel
- completion in the field: `@` members, `%` roles, `#` channels and `:` emojis (unicode and
  server), from the 2nd character on. The field shows `@Ana` and sending switches to the Stoat
  format (`<@id>`, `<%id>`, `<#id>`, `:id:`)
- **emoji picker** to react and to write: recent ones, server emojis (the open server first)
  and the unicode sections. Search is by name, in any of the three languages and ignoring
  accents (`heart`, `corazon`, `coração`), or by a pasted emoji. Compound ones (🧑‍🚀, 👩‍👧) only
  show up in the search, and flags appear as the two letters of the country: the grid draws
  one symbol at a time. They are sent normally
- grouped member list: one group per *hoisted* role (by rank, with the role color in the
  header), then online and offline; whoever did not come in Ready (e.g. offline) is fetched on
  demand when they appear in the chat, so they get their color
- profile (click on the member or `p` on a message): avatar, status, roles, bio and `Enter`
  to open the DM
- native **Discover** (`/discover` or `Ctrl+P` → Discover): servers, bots and themes from
  stt.gg with search by name/tag/description; `Enter` shows the invite and joins the server,
  adds the bot to the selected server or installs the theme (sanitized) into your presets.
  Joining by invite: `/invite stt.gg/CODE` (takes a link or a code)
- color emoji, CJK and symbols through automatic font fallback (fontconfig)
- **images**: 2×1 avatars on messages and in the member list, server icons (no icon:
  initials), inline image attachments (maximum height in the theme, ratio kept) and server
  emojis — decoded in an isolated process (see Security)
- **sending files**: `Ctrl+O` (with `Tab` completing the path; takes absolute paths,
  `file://` and quotes pasted after `~/`), dragging into the window or `Ctrl+V` with an image
  (PNG, JPEG, WebP, GIF) or a file copied in the file manager (`wl-paste` on Wayland, `xclip`
  on X11); the file stays **attached above the field** (preview, name, size and ✕); you can
  gather **up to 5 attachments** (the Stoat limit), write the text, and `Enter` sends
  everything in a single message; `Backspace` in the empty field removes the last attachment
  and ✕ removes that one; the status bar shows the progress
- **selecting text**: drag the mouse over the messages (it can go from one message to
  another; at the edge of the chat it scrolls). On release, the text goes to the clipboard and
  to the middle-button selection; lines broken by the window width become one again.
  `Ctrl+C`/`y` copy again, `Esc` or a click undoes it

**Server**
- **server menu** (right click on the server icon), only with what you can use: mark as read,
  create invite (copied to the clipboard), settings, copy ID and **leave the server** (with
  "do not tell others"; the owner does not leave: they transfer ownership or delete the server)
- **server folders**, stored in your account (valid everywhere you use it): in the server
  menu, "Move to folder…" (an existing name joins, a new name creates), "Take out of the
  folder" and move up/down; `/folder name` moves the open server. A click on the folder
  collapses/expands; right click renames, moves, marks everything as read or deletes it (the
  servers stay). The folder color shows on the name; collapsed, it adds up the mentions
- **server settings** (right click on the icon → Settings, or `/server`): editable overview
  (`n` name, `d` description, `i` icon, `b` banner; the owner can delete the server with `X` —
  type its name and then the account password or the 2FA code), **channels** (create
  text/voice, rename, description, delete; **categories** with `c`; `J`/`K` move the channel or
  category of the line, saving right away; `g` on a channel opens the category list and puts it
  in the chosen one; a new channel is born in the category of the selected line; `p` on a
  **category** opens **its own settings** — role rules, mature and slowmode —, which start
  empty and are stored in toca (`~/.config/toca/categorias.json`); `a` asks and **writes these
  settings to every channel of the category** (only what differs; a role without a rule in the
  category ends up without a rule in the channel), and a channel that joins the category (`g`,
  `J`/`K` or created in it) gets them by itself; `m` marks as mature, `t` slowmode; `p` opens
  the **channel rules by role**, showing who has a rule; `w` opens the **channel webhooks** —
  `n` creates and already copies the URL, `c` copies the URL, Enter renames, `x` deletes; the
  URL never shows on screen), **roles** (create, rename, color — gradients included —, hoist,
  delete; `J`/`K` change the order; `p` edits the permissions in a **draft**: Space goes through
  inherit → allow → deny, `s` saves everything at once and Esc warns before discarding; roles
  equal to or above yours and permissions you do not have show up locked), **members** (counter,
  `/` searches, `f` filters by role, Enter roles, `a` nickname, `k` kicks, `b` bans, `t` times
  out; the owner transfers ownership with `o`, which asks for the password), **emojis** (upload,
  rename, delete), invites and bans; in the member menu, **Roles…** gives/takes roles
- in the same settings: overview (name, owner, members, description and what you can do),
  **invites** (who created them, channel, uses and expiry; `n` creates one with expiry and use
  limit, e.g. `7d 10`; `Enter` twice revokes, `c` copies the link — needs "Manage server"),
  **bans** (with the reason; `/` searches by name or reason; `Enter` twice unbans — needs "Ban
  members") and **audit log** (who did what and when, with the reason; `/` searches, `m` loads
  older ones, `r` reloads — needs "View audit log"; the server keeps 30 days)
- **moderation** (in the participant or member menu, only when the server will accept it: role
  permission and a role above the person's; never on the owner or yourself): time out (60 s to
  1 week) or remove the timeout, kick, ban (optional reason, and deleting messages from the last
  hour up to 7 days). Whoever is kicked/banned leaves the call and goes back to the direct
  messages, with a notice

**Voice and video** (LiveKit)
- joins Stoat voice channels, publishes the microphone and plays the others (Opus 48 kHz)
- a voice channel opens **its chat**, with a call panel on top: state, join/leave button
  (`Alt+J` / `Alt+L`, a click, or `Tab` to the panel + `Enter`) and the participants, with
  whoever is speaking highlighted
- mute / deafen / leave, speaking indicator
- **audio screen** (`F3`, `/audio` or in the palette): microphone and output, microphone gain
  (up to 200%) with a live meter — also outside a call, for testing —, overall volume, **push
  to talk** with a configurable key and "join muted". Everything applies right away, even in the
  middle of a call, and is kept in `config.json`
- **call screen** (`Tab` twice on the voice channel, or the "View call" button): one card per
  participant (avatar, name in the role color, who speaks, volume) and a bar with mute, deafen,
  audio, join/leave and back to chat; `←→↑↓` chooses, `Esc` goes back
- **participant menu** (right click on a card, on a name in the panel or sidebar, on a member;
  or `Enter` on the call screen): volume (0–200%, `←→`, wheel or a click on the bar), mute only
  for me, view profile, send message, mention, copy ID. The volume is saved for the next calls;
  `+`/`-`/`0` also work on the chosen card
- **video in the call**: the call screen is a grid of cards — one per person (with **their
  camera inside the card**) and a **separate one for each shared screen** —, and all videos show
  at the same time (up to 8). `M` or a double click **maximizes** a card (the others go to a
  strip below, still with video); `F` puts it in **focus** (only that one, on the whole area,
  without the columns); `X`/`Esc` go back to the grid. VP8 only for now; each card asks the
  server for a size that matches the space it takes (270p in the grid, up to 1080p maximized)
  and each video is decoded in an isolated process. Outside the call screen nothing is subscribed
  or decoded
- **camera** (`Alt+C` or "◉ Camera" on the call screen): V4L2 webcam at 720p30 (MJPEG; without
  MJPEG, YUYV 640×480), VP8 at 1.7 Mbps; it can stay on together with the screen. The preview
  shows up like the screen one (`P` turns it off). `toca --camera-check` tests the capture
  without joining a call
- **sharing the screen** (`Alt+T` or "▣ Share screen" on the call screen): 720p30 VP8, without
  upscaling smaller screens. On Wayland through the ScreenCast portal + PipeWire (the compositor
  shows the picker), on X11 with MIT-SHM. `Alt+T` again stops; if the compositor stops sharing,
  toca notices and tells you. The preview of what others see opens by itself on the call screen; X closes only the preview, the stream goes on; `P` (or the
  "Preview" button) turns the preview off for good (`"screen_preview": false` in `config.json`)
- sends the audio level over RTP (`ssrc-audio-level` extension, RFC 6464), so the other
  participants see you speaking
- picks the fastest voice node (connection time) when the instance has several
- the channel shows `connecting…` while joining; if it fails, the reason stays in the status bar
  (`✗ voice: …`) and the channel is marked `failed` until the next attempt
- WebRTC (DTLS-SRTP), audio through SDL2 (works with PipeWire, PulseAudio and ALSA)
- joins **muted by default** (`"join_muted": false` in the config changes that)

**Themes** (see [docs/temas.md](docs/temas.md), in Portuguese)
- 26 general colors and 16 for the grid alone (borders, selection, time, links…), 7 border
  styles (`single rounded double heavy ascii dashed none`), 24 glyphs (Nerd Font accepted), 20
  layout options and the font (family, size, line height)
- **built-in editor** (F2) with live preview, H/S/L/A sliders, undo
- presets: save, rename, delete, import (file or clipboard) and export, in the toca format or in
  the Revite theme JSON
- 9 built-in presets: Toca Dark/Light, Opencode, Tokyo Night, Catppuccin Mocha, Gruvbox, Nord,
  Arasaka, Phosphor
- also from the command line (good for dotfiles): `toca --list-themes`, `--theme NAME`,
  `--import-theme FILE`, `--export-theme NAME FILE`, `--export-revite NAME FILE`,
  `--export-presets DIR`

## Security

- the default build is **ReleaseSafe**: bounds and overflow checks stay on in production, and the
  std allocator detects double free / use after free
- TLS from Zig's own std, checking certificate and hostname against the system CAs; **there is no
  option to turn verification off**. `http://`/`ws://` are only accepted for `localhost` (a local
  development instance). For a self-hosted Stoat with its own CA use `"ca_file": "/path/ca.pem"`
- the session token never goes in a Stoat URL (it goes in the body of `Authenticate` and in the
  header), stays in `~/.local/share/toca/session.json` with mode `0600` (toca refuses the file if
  others can read it) and is wiped from memory on exit; the password is never written and is zeroed
  in memory after login. (An exception imposed by the LiveKit protocol: the short-lived voice token
  goes in the voice signaling URL.)
- HTTP redirects are off — the token does not leak to another host
- Discover (stt.gg) uses a separate HTTP client, **without** the token; joining a server or adding
  a bot always asks for confirmation showing the name and the members
- remote content is sanitized before drawing: control and bidi characters (*Trojan Source*/RTLO
  style attacks) are dropped
- masked links (`[text](url)`) always show the real domain next to them, and opening any link asks
  for confirmation showing the full URL; only `http(s)` is accepted and the browser is called with
  `xdg-open`, no shell
- **images** (avatars, icons, attachments, emojis): always the WebP *preview* Autumn already shrinks
  on the server (128 px for avatars/icons, up to 1280 px for attachments), never the original;
  downloaded **without the session token**, without redirects (an animated GIF becomes a placeholder)
  and with a 4 MB limit. Decoding runs in a **separate process** (`toca --decode-helper`), with no
  environment and no inherited fds, under strict seccomp: only `read`/`write`/memory without
  `PROT_EXEC`/exit — opening a file, network, `exec` or `fork` kills the process at once — besides
  memory (512 MB) and CPU (20 s) limits. The app checks the dimensions and size of the answer and
  recreates the helper if it dies (up to 3 times a minute). Cache in `~/.cache/toca/media/` (0700,
  LRU, `media_cache_mb`)
- **call video** (screen shares): VP8 decoded with libvpx in a process of its own per stream
  (`toca --video-helper`), under the same seccomp as the images, with 1 thread, 768 MB of memory and
  frames up to 4 MB / 3840×2160. The app validates each answer and recreates the helper if it dies
- answers and messages have a maximum size (8 MB REST, 16 MB WebSocket); JSON is parsed into strict
  types, ignoring unknown fields
- theme import is strict: only known keys, validated colors, glyphs without control/bidi characters,
  bounded numbers, files up to 256 KB — and the imported file is always rewritten sanitized, never
  copied raw
- no plugins and no third-party code execution
- everything toca writes lives in `0700` directories / `0600` files, written atomically

## Building

Dependencies: Zig **0.17.x**, SDL2, FreeType, fontconfig, Opus, libdatachannel **0.25+**, libwebp, libpng,
libjpeg-turbo, libvpx, libX11, libXext, D-Bus and PipeWire (and a monospaced font; for color emoji,
Noto Color Emoji).

### Gentoo

```sh
emerge -av media-libs/libsdl2 media-libs/freetype media-libs/fontconfig \
           media-libs/opus media-libs/libwebp media-libs/libpng \
           media-libs/libjpeg-turbo media-libs/libvpx x11-libs/libX11 \
           x11-libs/libXext sys-apps/dbus media-video/pipewire media-fonts/noto-emoji
# optional, to paste images: gui-apps/wl-clipboard (Wayland) or x11-misc/xclip (X11)
# Zig 0.17: tarball at https://ziglang.org/download/
# libdatachannel is not in ::gentoo: build 0.25 and install it in /opt/libdatachannel
# (https://github.com/paullouisageneau/libdatachannel)
zig build -Drelease=true -Dlibdatachannel-prefix=/opt/libdatachannel --prefix ~/.local
~/.local/bin/toca --install-desktop   # once: application menu entry
toca
```

`--prefix ~/.local` installs the binary in `~/.local/bin` and the icon. `--install-desktop` writes
`~/.local/share/applications/toca.desktop` with the full path of the binary (the window manager menu
often does not have `~/.local/bin` in its `PATH`; repeat it only if the binary moves). Opened from a
terminal, toca **lets the terminal go** (the prompt comes back at once and closing the terminal does
not close the window); the log goes to `~/.local/share/toca/toca.log`. `toca --foreground` (or `-f`)
stays attached to the terminal, with the log on stderr.

There is a live ebuild in `packaging/gentoo/net-im/toca/` (use `ZIG=/path/zig` if Zig is not in the
PATH).

### Other distributions

Tested in clean containers (build, unit tests and isolated decoding) on Debian 13, Ubuntu 24.04 and
26.04, Fedora 45, Arch and openSUSE Tumbleweed, on x86_64. The window itself was not tested on these
distributions.

**1. Packages**

Debian and Ubuntu:

```sh
sudo apt install git curl xz-utils cmake g++ pkg-config libssl-dev \
  libsdl2-dev libfreetype-dev libfontconfig-dev libopus-dev libwebp-dev libpng-dev \
  libturbojpeg0-dev libvpx-dev libx11-dev libxext-dev libdbus-1-dev libpipewire-0.3-dev \
  xdg-utils fonts-dejavu-core fonts-noto-color-emoji
```

Fedora:

```sh
sudo dnf install git curl xz cmake gcc-c++ pkgconf-pkg-config openssl-devel \
  SDL2-devel freetype-devel fontconfig-devel opus-devel libwebp-devel libpng-devel \
  turbojpeg-devel libvpx-devel libX11-devel libXext-devel dbus-devel pipewire-devel \
  xdg-utils dejavu-sans-mono-fonts google-noto-color-emoji-fonts
```

Arch:

```sh
sudo pacman -Syu --needed git curl xz cmake gcc make pkgconf openssl \
  sdl2-compat freetype2 fontconfig opus libwebp libpng \
  libjpeg-turbo libvpx libx11 libxext dbus libpipewire \
  xdg-utils ttf-dejavu noto-fonts-emoji
```

openSUSE Tumbleweed (it already has libdatachannel 0.25: skip step 3):

```sh
sudo zypper install git curl xz pkgconf-pkg-config glibc-devel libdatachannel-devel \
  SDL2-devel freetype2-devel fontconfig-devel libopus-devel libwebp-devel libpng16-devel \
  libjpeg8-devel libvpx-devel libX11-devel libXext-devel dbus-1-devel pipewire-devel \
  xdg-utils dejavu-fonts google-noto-coloremoji-fonts
```

Optional, to paste images: `wl-clipboard` (Wayland) or `xclip` (X11), under that name everywhere.

**2. Zig 0.17.1**, the official tarball (the Arch `zig` package is the same version):

```sh
curl -LO https://ziglang.org/download/0.17.1/zig-x86_64-linux-0.17.1.tar.xz
echo "3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a  zig-x86_64-linux-0.17.1.tar.xz" | sha256sum -c
tar xf zig-x86_64-linux-0.17.1.tar.xz
export PATH="$PWD/zig-x86_64-linux-0.17.1:$PATH"
```

**3. libdatachannel 0.25.** Debian and Ubuntu do not package it, and the ones in Fedora and Arch are too
old for video:

```sh
git clone --recursive --shallow-submodules --depth 1 -b v0.25.0 \
  https://github.com/paullouisageneau/libdatachannel
cmake -S libdatachannel -B libdatachannel/build -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX=/opt/libdatachannel -DCMAKE_INSTALL_LIBDIR=lib \
  -DNO_EXAMPLES=ON -DNO_TESTS=ON
cmake --build libdatachannel/build -j"$(nproc)"
sudo cmake --install libdatachannel/build
```

**4. toca**

```sh
git clone https://github.com/GhisoOF/toca
cd toca
zig build -Drelease=true -Dlibdatachannel-prefix=/opt/libdatachannel --prefix ~/.local
~/.local/bin/toca --install-desktop   # once: application menu entry
~/.local/bin/toca
```

On openSUSE, drop `-Dlibdatachannel-prefix=…`. Sharing the screen on Wayland also needs
`xdg-desktop-portal` with the backend of your environment (GNOME, KDE, wlroots…), which full desktops
already bring. Outside x86_64 toca shows no images or videos: the isolation of the decoders only exists
for that architecture.

### Build options

| option | effect |
|---|---|
| `-Drelease=true` | ReleaseSafe (recommended) |
| `-Dlean-alloc=true` | uses the libc malloc: less RAM, less checking |
| `-Dstrip=false` | keeps symbols (so portage does the stripping) |
| `-Dlibdatachannel-prefix=DIR` | where libdatachannel is, if not the system one |

### Windows

There is no native Windows version. The way to go is WSL 2, which runs graphical Linux programs (**not
tested with toca yet**). In PowerShell, `wsl --install -d Ubuntu-24.04`; then, inside Ubuntu, the
Debian/Ubuntu steps above. Do not expect the camera, screen sharing and notifications to work there: they
depend on services WSL does not bring.

## Using it

The login shows up on the first run. The default instance is `https://stoat.chat/api` (change the
"Instance" field for a self-hosted Stoat).

### Language

Portuguese, English or Spanish, in `F4` → Language (applies right away). "automatic" follows the
system (`LC_ALL`, `LC_MESSAGES`, `LANG`); whatever is neither Portuguese nor Spanish gets English.
Slash commands take their name in all three languages (`/search`, `/buscar`), and so does the emoji
search.

### Several accounts

`Alt+A` (or a click on your name in the status bar) opens the account list. Up to 4 accounts stay
connected at the same time; the window shows one at a time:

- `Enter` switches account in this window (draft, open channel and scroll position of each account
  are kept). Switching leaves the call, which belongs to the previous account.
- `j` opens the chosen account **in another window** (`toca --account N`): the window manager puts
  both side by side, each one with its own account.
- `a` adds an account (it can be from another instance); `Esc` on the login cancels.
- `x` removes an extra account (logs it out and deletes the saved session).

Mentions and unreads of the other accounts show in the status bar (`⇄ someone @2`), and a mention in
them also flashes the window. The window title says which account is in it.

| shortcut | action |
|---|---|
| `Ctrl+K` | go to channel/DM/server (fuzzy search) |
| `Ctrl+P` | command palette (status, density, logout…) |
| `Alt+A` | accounts: switch, add, open in another window |
| `F2` / `Ctrl+T` | theme editor |
| `F1` / `?` | all shortcuts (`↑↓` scrolls if they do not fit) |
| `Alt+↑/↓`, `J`/`K` | previous/next channel |
| `Alt+Shift+↑/↓`, `[`/`]`, `Alt+1…9` | previous/next server, n-th one (in column order, counting the ones inside folders) |
| `Alt+0..9` | DMs / server N |
| `Tab` / `Esc` | switches between INSERT (typing) and NORMAL (navigating) |
| `Enter` / `Shift+Enter` | send / new line |
| `@name` `%role` `#channel` `:emoji:` | completion list (`↑↓`, `Tab`/`Enter` picks, `Esc` closes) |
| `↑` with an empty input | edit your last message |
| NORMAL: `j k g G` | move the selection |
| NORMAL: `r e d + y o` | reply, edit, delete, react, copy, open links/attachments |
| `Alt+E` / `/emoji` / 🙂 button in the field | pick an emoji for the message (`Shift+Enter` puts it and keeps choosing) |
| emoji picker | typing searches; `↑↓←→` moves, `Tab`/`Shift+Tab` changes section (or click on the icon), `PgUp/PgDn`, `Enter`/click picks, `Esc` closes |
| click on a reaction | adds or removes yours; the `+` at the end opens the picker |
| `/` in the field | command list with description and shortcut: `Enter` runs, `Tab` completes (for those that take an argument, e.g. `/search text`) |
| right click on the message / NORMAL: `m` | message menu with the shortcut of each action |
| status bar, on the right | the only place for the general shortcuts, all clickable: `▣ servers` `▣ channels` `▣ members` switches (collapse/show each panel), `^K go to`, `^P menu` (every command, with its shortcut) and `F1 help` |
| `Ctrl+F` / `/search text` | search in the channel (Enter on the result goes to the message) |
| `/from @member [text]` / right click on the member → "Messages in the server" | messages from a member in every channel of the server, with optional text; the server does not filter by author, so toca goes through the channels (up to the 1000 latest of each; with text, it uses the channel search) and shows the progress; Enter opens the channel at the message |
| `/account` | my account: display name, bio, avatar, status; sessions (rename, end one or all the others — asks for the password) |
| window footers (settings, server, bots, friends, account, moderation…) | each action is a button with the key and what it does: **clicking the button is the same as pressing the key**. Buttons wrap into several lines when the window is narrow (nothing is cut), only the ones you can use show up, and the mouse wheel moves in the list. Tabs and `◂ ▸` arrows are clickable too; a double click on a line is Enter |
| `/server-menu`, `/member @name`, `/folder-menu` | the right click menus from the keyboard (server icon, member, folder) |
| `/bots` | my bots (the ones I created): `n` creates; Enter opens the sheet — username, display name, bio, avatar, public/private, interactions URL; hidden token (`c` copies, `r` shows/hides, "Generate new token" asks for Enter twice); `l` copies the invite link, `i` the ID, `a` adds it to a server I can manage or to a group, `x` deletes (asks for the account password, or the 2FA code) |
| `/friends` | friends, requests and blocked: Enter DM/accepts, `x` undoes/declines/unblocks, `b` blocks, `n` request (name#1234), Space + `g` creates a group |
| `/pinned` | pinned messages of the channel; NORMAL: `P` pins/unpins (with permission) |
| click on the image / NORMAL: `v` | view the large image: `←`/`→` (or mouse wheel, click on the halves) go through the images of the channel, `o`/`Enter` opens the original in the browser, `Esc` closes |
| NORMAL: `s`, `u` | reveal/hide spoiler, go to the replied message (looks in the history) |
| `Ctrl+O` or `/attach path` | attach file (`Tab` completes the path); `Enter` sends it with the text of the field |
| dragging a file into the window | attach file |
| `Backspace` with the empty field | remove the last attachment (up to 5 per message) |
| dragging the mouse over the messages | select and copy text (`Ctrl+C`/`y` copy again) |
| `Ctrl+V` | paste: an image or copied file becomes an attachment; otherwise, text |
| `Ctrl+Shift+V` | paste only the text |
| `Alt+J`, `Alt+L` | join the call of the open voice channel, leave voice |
| `Ctrl+M`/`Alt+M`, `Alt+D` | mute, deafen |
| `F3` / `/audio` | audio settings (devices, gain, push-to-talk) |
| `F4` / `/settings` | settings: language, notifications, typing, time, avatars, density, images, window |
| call screen: `←→↑↓` `Enter` `+` `-` `0` `Esc` | choose, menu, volume, mute, back to chat |
| call screen: `M` / double click, `F`, `X` | maximize the chosen card, focus only on it, back to the grid |
| `Alt+C` | turns the camera on/off (in the call) |
| call screen while sharing: `P` | turns the preview of what you share on/off, on your cards (kept in `config.json`) |
| right click on a participant or member | menu (volume, mute, profile, message, mention, copy ID; time out/kick/ban with permission) |
| `Alt+S` / `Alt+H` / `Alt+B` | collapse/show servers / channels / members (kept in the theme) |
| `Alt+Z` | chat only: collapses every panel; again, brings the previous ones back |
| `AltGr` (right Alt) | belongs to the keyboard layout (`AltGr+,` = ç on us-intl); the `Alt+…` shortcuts use the **left** Alt |
| mouse | click on servers/channels/messages, wheel scrolls, double click replies |

Files:

```
~/.config/toca/config.json     language, instance, ca_file, renderer, voice…
~/.config/toca/theme.json      active theme
~/.config/toca/themes/*.json   your presets
~/.local/share/toca/session.json   session (0600)
~/.local/share/toca/contas/N/      other accounts: session.json + conta.json (instance, last channel)
~/.cache/toca/media/           image preview cache (0700, LRU)
```

`config.json` (every key is optional; the most common ones can also be changed on the `F4` screen,
which writes here):

```json
{
  "language": "auto",
  "instance": "https://stoat.chat/api",
  "ca_file": null,
  "renderer": "software",
  "video": "auto",
  "join_muted": true,
  "flash_on_mention": true,
  "notifications": true,
  "notify_sound": true,
  "send_typing": true,
  "cedilha": true,
  "mic_gain": 100,
  "out_volume": 100,
  "mic_device": null,
  "out_device": null,
  "mic_mode": "open",
  "ptt_key": "Right Ctrl",
  "user_volumes": {},
  "media": "on",
  "media_cache_mb": 200,
  "discover_url": "https://stt.gg"
}
```

`language`: `"auto"`, `"pt"`, `"en"` or `"es"`.

`cedilha`: the dead key `'` + `c` writes "ç" (outside a `pt_*` locale X would give "ć"); `false`
leaves it as the system says.

`notifications`: system notifications (D-Bus, `org.freedesktop.Notifications`). By default, only
mentions in servers and everything in DMs/groups; nothing from the open channel while the window has
focus, from your own messages, from blocked people or from the notes; nothing when **Busy** and only
mentions when in **Focus**. The level (all, mentions only, nothing, default) and the mute (15 min,
1 h, 3 h, 8 h, 24 h or until turned back on) are in the server menu (right click → Notifications…), on
the channel right click or in the palette (`Ctrl+P` → Notifications…). They live in your account
settings, so they apply everywhere you use it. A muted channel or server is dimmed and has no counter.
`notify_sound` asks the notification server for the message sound (`sound-name` hint; it is the one
that plays it, according to the system sound theme). Clicking the notification opens the channel (and
switches account, if it belongs to another one).

`recent_emojis`: the last 36 emojis used ("recent" section of the picker), written on exit. They stay
on this computer only.

`media`: `"on"` shows images, `"click"` shows avatars/icons/emojis but keeps attachments hidden until
you click or select the message and press `v` (which also opens the large image), `"off"` downloads
nothing. `media_cache_mb` is the ceiling of the preview cache (`~/.cache/toca/media/`).

Voice: `mic_gain`/`out_volume` in % (0–200); `mic_device`/`out_device` by the name SDL lists (`null` =
system default; if the device goes away, it falls back to the default); `mic_mode` `"open"` (always
open, `M` mutes) or `"ptt"` (push to talk, holding `ptt_key` — an SDL key name, such as `"Right Ctrl"`
or `"F12"`); `user_volumes` keeps the local volume of each user (id → %). Push-to-talk only works while
the toca window has focus: SDL does not see keys from other windows (a global shortcut on Wayland would
need the GlobalShortcuts portal).

`renderer: "software"` (default) does not load OpenGL — for a text grid it is fast and saves ~100 MB.
Use `"gpu"` if you prefer acceleration.

`video: "auto"` (default) picks the driver from the session: native Wayland when there is
`WAYLAND_DISPLAY`, X11 otherwise. Use `"x11"` to force XWayland or `"wayland"` to force Wayland; the
`SDL_VIDEODRIVER` variable beats both. On Wayland, SDL2 only shows a software frame through a GL texture,
so there `"software"` also loads the OpenGL stack. Under XWayland a dragged file may arrive without its
path; on native Wayland it works.

## Tests

```sh
zig build test                          # unit tests (themes, JSON, store, markdown, ws, protobuf…)
python3 tests/mock_server.py &          # fake Stoat (REST + Bonfire) on :14702
tests/run_ui.sh                         # opens toca against the fake server (in a temporary HOME)
zig build voice-probe && ./zig-out/bin/rtc-loopback   # local WebRTC: Opus over DTLS-SRTP
./zig-out/bin/rtc-loopback renegociar                 # same, with the audio arriving in a renegotiation
LK_URL=ws://127.0.0.1:7880 tests/voice_test.sh        # end-to-end voice against a local LiveKit (Docker)
PYTHONPATH=<protoc out> python3 tests/proto_check.py ./zig-out/bin/proto-check
toca --decode-file photo.jpg            # decodes in the isolated process (checks the sandbox)
toca --media-check avatars <id>         # downloads an Autumn preview + cache + decoding
toca --discover-check                   # reads the three Discover tabs of stt.gg (no token)
toca --members-check [server]           # downloads the member list (default: server of the last channel) and checks it
toca --video-check                      # decodes a VP8 test video in the isolated process and times it
toca --screen-check                     # captures the screen (portal on Wayland, XShm on X11) and encodes 720p30 for 5 s
```

### A real Stoat, locally (without touching stoat.chat)

To test end to end (voice, streaming, moderation, server menu) with several accounts, run the
[self-hosted Stoat](https://github.com/stoatchat/self-hosted) in Docker **on localhost only** (toca
accepts `http`/`ws` only for localhost):

- the self-hosted compose without `web`/`pushd`/`gifbox`, ports bound to `127.0.0.1` (Caddy on `:8880`,
  LiveKit `7881` and `50000-50100/udp`), `restart: on-failure` (does not start by itself at boot);
  `Revolt.toml` with hosts `http://localhost:8880/…` and `ws://localhost:8880/{ws,livekit}`;
  `livekit.yml` with `node_ip: 127.0.0.1`
- `python3 tests/stoat_local.py setup` creates the accounts `dono` (owner), `mod` (moderator role with
  kick/ban/timeout), `alvo` (target) and `visita` (guest), the server "Toca Local" (text, voice, role,
  invite) and a server owned by `visita` (to test leaving); each account gets a logged-in test HOME:
  `HOME=~/stoat-local/toca/home-dono XDG_CONFIG_HOME= XDG_DATA_HOME= toca`
- `python3 tests/stoat_local.py readmitir alvo` unbans the account and puts it back
- two tocas on different Xvfb displays (`:99`, `:98`) with `SDL_AUDIODRIVER=dummy` can call, stream and
  moderate each other; `toca --voice-check "Sala de voz"` with the HOME of an account uses a synthetic
  tone (it does not open the PC audio)

## Testing voice (without a server of your own)

You do not need a self-hosted Stoat — it can be tested on the regular stoat.chat:

1. **Automatic diagnostics.** Log in to toca once (the session is saved) and run:

   ```sh
   toca --voice-check                 # lists the voice channels of your servers
   toca --voice-check "Voice room"    # joins and checks each step
   toca --voice-check "Voice room" --mic   # same, using your real microphone
   toca --voice-check "Voice room" --watch # waits for someone to share a screen and watches ~15 s
   ```

   It checks: Stoat voice token → LiveKit signaling → media connection (ICE + DTLS-SRTP) → microphone
   published → **the server marking you as "speaking"** (proof that your audio arrived and was decoded
   there) → audio arriving from others. Without `--mic` it sends a 440 Hz tone for up to 25 s, so use an
   empty channel or warn whoever is in it.

   At the end it prints statistics (Opus frames sent, RTP packets received, decodable frames, microphone
   peak), whether the server accepted the audio level extension and the connection quality the server
   sees. With the debug build (`zig build`) the `debug(voz)` logs of each signaling step also show up —
   never with the token.

2. **Receiving:** join the same channel on another device, with another account, and speak — the
   diagnostics show audio arriving from other participants, and in the open toca the name of whoever
   speaks lights up in the channel list.

3. **In the window:** during a call, the status bar shows the microphone meter (`mic ▅`) and
   `◉ you are heard` when the server detects your voice.

Without any account, you can use a local LiveKit through Docker:

```sh
docker run --rm --network host livekit/livekit-server --dev   # keys devkey/secret
LK_URL=ws://127.0.0.1:7880 tests/voice_test.sh               # two clients, A → B
```

## Known limitations

- the sound of the shared screen is not sent yet (only the image)
- the call belongs to one account: switching accounts in the same window leaves it (in a second window,
  `j` in `Alt+A`, each account can be in a call)
- GIFs and animated images are not shown (Autumn only makes a static preview of avatars/icons; the rest
  would mean downloading the original) — `o` opens them in the browser
- server management without system message channels and role/channel icons; renaming/deleting a webhook
  only works on instances with webhooks enabled
- custom CSS in imported themes is ignored (there is no CSS in a grid)
- the log (`toca.log`) and the code comments are in Portuguese only

## License

[WTFPL 2](LICENSE): do what you want.
