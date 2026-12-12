<p align="center">
  <img src="assets/logo.png" width="180" alt="Zing icon — a yellow lightning bolt bursting out of a magenta square">
</p>

<h1 align="center">Zing</h1>

<p align="center"><b>The right GIF, right now.</b></p>

<p align="center">
  <a href="https://github.com/jimmymarsanico/zing/releases/latest"><img src="https://img.shields.io/github/v/release/jimmymarsanico/zing?label=download" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-blue" alt="macOS 13+">
  <a href="https://github.com/jimmymarsanico/zing/actions/workflows/ci.yml"><img src="https://github.com/jimmymarsanico/zing/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/github/license/jimmymarsanico/zing" alt="MIT license">
</p>

Zing is a tiny macOS menu bar app for people who answer messages in GIFs. Press a hotkey, type a few letters, press Return: the GIF is on your clipboard and the app you were in never lost focus, so ⌘V drops it straight into iMessage or Slack.

What lands on the clipboard is **the GIF file itself**: a real animated GIF, never a frozen thumbnail and never a link.

<p align="center">
  <img src="assets/screenshot.png" width="720" alt="The Zing panel showing a grid of animated GIF results for “excited cat”, with the first one selected">
</p>

## Features

- ⚡️ **Summon, type, Return** — a Spotlight-style panel opens in about 20 ms; results are moving about a third of a second after your last keystroke
- 🎞 **A grid that's alive** — every preview animates, in justified rows at each GIF's own shape
- ⌨️ **All keyboard** — arrow keys move through the grid while you keep typing; Return copies and closes
- 📋 **Pastes as a GIF** — one file on the clipboard, nothing else: no stray URL, no still frame
- 🚀 **Instant Return** — the selected GIF downloads in the background the moment you pause on it, so the copy is usually already done when you ask for it
- ⭐️ **Favorites and recents** — star a GIF with ⌘D; favorites and the GIFs you copied lately are waiting whenever the panel opens (favorites are kept on disk, so they survive Tenor deleting them)
- 💾 **Save to Desktop** with ⌘S, under a readable filename
- 🪶 No Dock icon, no account, no API key, no telemetry, zero third-party dependencies

## Install

1. Download the latest `Zing-x.y.z.dmg` from the [releases page](https://github.com/jimmymarsanico/zing/releases/latest).
2. Open the DMG and drag **Zing** into **Applications**.
3. Launch Zing — a lightning bolt appears in your menu bar, and Settings opens on first run to show you the shortcut (⌃⌘G unless you change it).

### "Zing can't be opened" on first launch?

Zing is open source and isn't notarized by Apple (that requires a paid developer subscription), so macOS may warn you the first time. Two ways to proceed:

- Open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**, _or_
- Clear the quarantine flag from Terminal:

  ```sh
  xattr -cr /Applications/Zing.app
  ```

You only need to do this once. If you'd rather not trust a downloaded binary at all, [build it from source](#build-from-source) in about a minute.

The first time you save a GIF, macOS asks whether Zing may write to your Desktop. Because the app is ad-hoc signed, macOS asks again after each update.

## Usage

Press **⌃⌘G** anywhere (or click the bolt in the menu bar), type, and pick.

| Key | What it does |
|---|---|
| **⌃⌘G** | Open or close Zing (change it in Settings) |
| _type_ | Search — typing always goes to the search field |
| **← → ↑ ↓** | Move the selection through the grid |
| **⌘↑ / ⌘↓** | Jump to the first / last GIF; **Page Up / Page Down** move three rows |
| **↩ Return** | Copy the selected GIF and close; then ⌘V wherever you were. Pressed before the results arrive, it copies the first one when they do |
| **⌘C** | Same as Return, unless you have text selected in the search field |
| **⌘S** | Save the selected GIF to your Desktop |
| **⌘D** | Add or remove a favorite |
| **Esc** | Cancel a copy that is still downloading, else clear the search, else close |
| **Tab / ⇧Tab** | Next / previous GIF |
| **⌘W** | Close |
| **⌘,** | Settings |

With the mouse: click a GIF to copy it, hover for the favorite and save buttons, and right-click for everything, including **Copy Link** for the times you do want the tenor.com URL.

The arrow keys belong to the grid, so to move the caret inside the search field use **⌥←/→** or **⌘←/→**. While a copy is downloading, every key except Esc is ignored, so a reflexive ⌘V cannot cancel it; clicking away lets it finish in the background and a small HUD confirms it.

Reopen Zing within 20 seconds and your search is still there, selected, so typing replaces it; after a copy or a longer gap it opens fresh.

With nothing typed, the panel shows your **Favorites**, the GIFs you **recently copied**, and what's **trending**. Keep scrolling (or arrowing) and more results load.

Right-click the menu bar bolt for **Settings…** and **Quit Zing**. Settings holds the shortcut recorder, launch at login, Clear Recents, and a Quit button.

## How it works

### Where the GIFs come from

Tenor no longer hands out API keys, so Zing has none. It talks to the same JSON endpoint that tenor.com's own search page uses (`tenor.googleapis.com/v2/search` and `/featured`), with the key that page embeds. The key is read at runtime from a tenor.com page (`<script id="data">`, base64 JSON, field `API_V2_KEY`), cached, refreshed at most daily, and re-read immediately if a request is rejected; it is never written into this repository.

If that endpoint or the key lookup fails for any reason (including the JSON host alone being unreachable), Zing falls back to fetching the tenor.com search page itself and reading the results embedded in its `<script id="store-cache">`. They are located by shape (an object with a `results` array whose entries have `media_formats`) rather than by key name. This route is slower, gives one page of results, and mangles punctuation.

**Both routes are undocumented and will break someday.** That is the honest cost of not having a key. Everything Tenor-specific lives in two files (`TenorProvider.swift`, `TenorParser.swift`) behind a small `GIFProvider` protocol, failures show up in the panel as a plain message rather than an empty grid, and one command tells you what broke:

```sh
/Applications/Zing.app/Contents/MacOS/Zing --smoke-test --live
```

Zing asks for one page per settled query (160 ms debounce), cancels superseded requests, and caches responses in memory. Results flagged `static` or `sticker` are dropped, so everything in the grid moves.

### The clipboard

A copy downloads the full GIF to `~/Library/Caches/com.jimmymarsanico.Zing/gifs/<id>/<readable-name>.gif` and puts exactly one item on the pasteboard whose only declared type is `public.file-url`.

- No raw GIF data: adding `com.compuserve.gif` makes macOS also advertise a single-frame `public.tiff`, which is how pastes end up frozen.
- No string and no web URL: those are where the stray link comes from.

The file stays put after the panel closes (the paste needs it). The cache is pruned to 7 days or 100 MB, and never anything used in the last hour. `--smoke-test` asserts this whole contract.

Full GIFs can be large (the median on a results page is about 1.3 MB; the largest seen was 13.9 MB). Above 5 MB Zing takes whichever of Tenor's `gif` and `mediumgif` renditions is smaller. If you press Return before a download finishes, the panel stays open, dims everything else, shows progress, and completes the copy when the file lands.

### The grid

Fifty animating images is the part that is easy to get wrong, so it was measured. Zing uses a native `NSCollectionView` with a justified-rows layout; each cell's preview is an animated WebP decoded by ImageIO.

- Decoded frames are the expensive thing: one 200×150, 41-frame preview is about 5 MB decoded, so a decoded page of 50 would be around 245 MB. Zing never holds them. Each visible preview keeps its _encoded_ bytes and decodes frames in order, just before they are due, on a background queue: about 0.3 ms per frame for Tenor's small `tinywebp` and about 1 ms for the full-size `webp`, measured on an M1.
- One shared timer drives every visible cell, decodes the due frames in parallel, and commits them in a single main-thread transaction. If the main thread is busy, ticks are skipped rather than queued.
- The small preview appears first (fast: a few tens of kilobytes). Once scrolling and the selection have been still for 300 ms, the cells on screen are swapped to the sharp `webp` rendition without restarting their animation. `tinywebp` alone is only 200 px wide and looks soft on a Retina display.
- Only cells on screen exist. Players for GIFs that scrolled away are paused and dropped, and all decoding stops when the panel is hidden. After a minute hidden the decoders are released too; tiles keep their last frame, so the next summon still opens on pictures.

Measured on an M1 MacBook (release build, `Zing --timings`):

| | Measured | Target |
|---|---|---|
| Summon → panel shown and focused | ~20 ms typical, ~55 ms the first time, ~50 ms after a long absence | < 100 ms |
| Last keystroke → results (includes the 160 ms debounce) | ~240 ms | |
| Last keystroke → first moving preview | ~340 ms | < 700 ms |
| Repeated query | < 1 ms | instant |
| Return → on the clipboard, GIF prefetched | ~2 ms | < 300 ms |
| Return → on the clipboard, not prefetched (2.6 MB) | ~400–600 ms, with progress | |
| Type a query and press Return immediately → on the clipboard | ~570 ms (0.7 MB GIF) | |
| 21 sharp previews animating | ~300 frames/s, ~45% of one core, ~100 MB app footprint | bounded |

A `WKWebView` grid was the fallback plan and was not needed.

### The panel

The panel is a non-activating `NSPanel` that can become key: it takes your typing while the app you were in stays frontmost, which is why ⌘V works the instant the panel closes. The global hotkey uses Carbon's `RegisterEventHotKey`, which needs no Accessibility permission. Nothing leaves your Mac except requests to Tenor.

## Build from source

Requires macOS 13+ and the Xcode Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/jimmymarsanico/zing.git
cd zing
./Scripts/build_app.sh     # → build/Zing.app
./Scripts/install.sh       # build, copy to /Applications, relaunch
./Scripts/package_dmg.sh   # → dist/Zing-x.y.z.dmg (optional)
./Scripts/test.sh          # unit tests
```

If `swift` fails with a message about the Xcode license (common right after a macOS update), either accept it with `sudo xcodebuild -license`, or point the tools at the Command Line Tools instead; the scripts do this for you when they detect the problem:

```sh
export DEVELOPER_DIR=/Library/Developer/CommandLineTools
```

With only the Command Line Tools installed the build is for your Mac's own architecture rather than universal, and `Scripts/test.sh` adds the flags Swift Testing needs there.

The app can check itself from the command line:

| Command | What it does |
|---|---|
| `Zing --smoke-test` | Offline checks against saved fixtures: parsers, size policy, filenames, layout, cache pruning, clipboard contract. This is what CI runs. |
| `Zing --smoke-test --live` | Adds key discovery, live search and trending, paging, the page fallback, and a real download + clipboard check. |
| `Zing --toggle` | Asks the running app to show or hide the panel, through the hotkey's code path. |
| `Zing --timings [query]` | Drives a real panel and prints the timings above, plus keyboard checks using real key events. |
| `Zing --snapshot <dir> [query] [--dark]` | Renders every panel state to PNGs, offscreen. |
| `Zing --dump-icons <dir>` | Renders the menu bar glyph and app icon to PNGs. |

All of these except `--toggle` run in a throwaway environment: they never touch your settings, favorites, recents, clipboard or Desktop.

The app icon is drawn in code — regenerate it with `swift Scripts/make_icon.swift`.

## Roadmap

- **More providers.** Giphy, Klipy and GetYarn would each be another `GIFProvider`; the panel does not know Tenor exists.
- **Tenor favorites sync.** Favorites are local in 1.0. Tenor's own favorites live behind a signed-in account: the site's embedded config carries a Google sign-in client ID, so syncing would mean running Tenor's Google OAuth flow inside Zing and calling account endpoints that are private and undocumented. None of that was attempted for 1.0; the first step would be to capture what tenor.com sends when you favorite a GIF while signed in.
- **Auto-paste.** Pasting into the frontmost app for you needs the Accessibility permission, which an ad-hoc-signed build loses on every update. Worth doing once builds are signed with a stable identity.
- Search-suggestion chips, a choice of save folder, a content-filter setting, stickers.

## License

[MIT](LICENSE) © Jimmy Marsanico

GIFs are served by [Tenor](https://tenor.com) and belong to their owners. Zing is not affiliated with Tenor or Google.
