# Zing — build brief

Zing is a macOS menu bar app for finding a GIF and getting it onto the clipboard as fast as possible. This brief is the full specification for building, reviewing, shipping and installing version 1.0.

## Why this exists

Jimmy uses GIFs constantly in iMessage and Slack. The app he relies on today, Tenor's "GIF Keyboard" (`/Applications/GIF Keyboard.app`, an Intel-only binary), will stop working on his M1 Mac as macOS drops Intel compatibility. Tenor's public API is closed to new clients, so the replacement cannot depend on an API key.

He has two menu bar apps he likes and uses daily, Hoot and Aux (github.com/jimmymarsanico/hoot and /aux). Zing is the third sibling: same stack, same repo layout, same install story, same level of polish.

He named two things that matter above everything else:

1. **Speed.** GIF Keyboard is fast and Zing has to feel at least as fast. Summon, type, see moving results, pick, gone.
2. **Sharing that works.** Today, "copy GIF" on tenor.com followed by paste into iMessage gives him the GIF plus a URL. He wants only the GIF file, and it must paste as a real animated GIF, never a frozen thumbnail and never a link.

He will come back and test it live on his machine without having watched the build, so the app has to be installed, running, and self-explanatory on first use.

## Product: version 1.0

### The core loop

1. A global hotkey (default ⌃⌘G, matching Hoot's ⌃⌘H and Aux's ⌃⌘A; re-recordable in Settings) or a left-click on the menu bar icon opens a floating search panel with the search field already focused. Right-click or control-click on the icon shows a small menu: "Search GIFs", "Settings…", "Quit Zing".
2. Typing searches Tenor after a short debounce.
3. Results appear as a grid of animated previews in justified rows (fixed row height, each GIF at its own aspect ratio), with the first result selected.
4. Arrow keys always move the grid selection, in all four directions, even though the search field has focus; typing always goes to the search field. Return copies the selected GIF and dismisses the panel. Clicking a GIF does the same.
5. The app he was in never lost focus, so ⌘V pastes immediately.

Esc closes the panel (first Esc clears a non-empty query, second closes, as in Spotlight). Clicking outside closes it.

With an empty query the panel shows, in this order and each only when non-empty: a Favorites section, a Recents section (GIFs he has copied, most recent first, capped at a couple of rows), then Trending from Tenor. Trending is always present, so the panel is never blank.

### Actions on a GIF

- **Copy** (Return, or click): the full-quality GIF goes to the clipboard as a file. This is the primary action and must be reachable with zero mouse use.
- **Save** (⌘S, and a button on hover): writes the GIF to `~/Desktop` with a readable filename derived from its title, never overwriting an existing file.
- **Favorite** (⌘D, and a button on hover): toggles a local favorite. Favorites persist across launches and are browsable from the empty-query state.
- **Copy link**: only in the right-click menu; copies the tenor.com page URL as plain text, for the cases where he does want a link.

A right-click context menu on a GIF offers all four. Hover buttons must not steal the click that means "copy".

Every action gets brief, unmistakable confirmation (for copy, the panel is dismissing, so use a small HUD in the style of Aux's `HUD.swift`: "Copied").

### Clipboard contract

This is the requirement most likely to be subtly wrong, so it is a fixed, tested contract. The shape below was verified on private pasteboards during review of this brief.

- Download the full GIF to a real file on disk at `<cache>/<tenor id>/<readable-name>.gif`. The per-id directory keeps readable names from colliding ("thumbs-up.gif" is common).
- Write the general pasteboard with exactly one item whose only declared type is `public.file-url`, pointing at that file (`writeObjects([url as NSURL])` produces this; the system adds its own legacy filename types, which is expected).
- Do not add raw `com.compuserve.gif` data. Doing so makes the system also advertise `public.tiff`, a single static frame, which is exactly how a paste ends up as a frozen thumbnail.
- Do not add any string or web-URL representation. The stray link he gets today comes from those.
- The copied file has to outlive the paste. Do not delete it on panel close; prune the cache by age and size instead, and never prune a file copied in the last hour.

The automated check performs a copy and asserts: one pasteboard item; its declared types are exactly `public.file-url`; no `http` string is readable from the pasteboard under any type (note that `public.file-url` conforms to `public.url`, so assert on content, not on type conformance); the file exists, starts with `GIF8`, and has more than one frame.

Tenor flags some results as `static` (single-frame memes). Exclude static-flagged results and stickers from the grid so that everything Zing shows is a moving GIF, and so the frame-count assertion is always valid.

The real paste into Messages and Slack cannot be verified by an agent: never drive Messages, Slack or any other chat app, and do not try to script pastes into other apps at all (this shell has no Accessibility permission, and requesting it would raise a prompt nobody is there to answer). That paste is the one thing Jimmy checks himself; list it first under what he needs to do by hand.

### Favorites and Tenor accounts

Favorites are local only in 1.0. Favoriting stores the GIF's metadata in a JSON file in Application Support and also keeps the GIF file and its preview in a favorites directory there, outside the prunable cache, so a favorite still works if Tenor later removes it. Syncing favorites to a Tenor profile would need Tenor's login and private endpoints; leave it out, and record what you learned about feasibility in the README's roadmap section so the next version can pick it up.

### Settings

A small Settings window in the Hoot/Aux style: record the hotkey, toggle launch at login (default off), clear recents. It opens automatically on first launch so the hotkey is discoverable, and is also reachable from a gear button in the panel's footer. Unlike the siblings, Zing ships with a default hotkey already set, because the app is useless without one.

### Out of scope for 1.0

Other providers (Giphy, Klipy, GetYarn), Tenor account login, search-suggestion chips, a save-folder chooser (Save always goes to Desktop), a content-filter setting, auto-paste into the frontmost app (needs Accessibility permission, which ad-hoc-signed builds lose on every rebuild), stickers, uploads. Structure the code so these are easy to add, as described below, but do not build them.

## Data source

There is no registered API key. Zing talks to the same JSON endpoint that tenor.com's own web page uses, with the key that page embeds. All of the following was verified working from a plain HTTP client on 2026-12-12.

**Primary: the site's JSON endpoint.**

- `GET https://tenor.googleapis.com/v2/search?key=<key>&client_key=tenor_web&q=<query>&limit=50&contentfilter=low&media_filter=<formats>` returns 50 results in 0.10–0.21 s, about 18 KB gzipped. Pass `pos=<next>` from the previous response for the next page (page 2 returned 50 new results with no overlap). `/v2/featured` with the same parameters returns trending.
- The key is not secret but is not ours: read it at runtime from any tenor.com page, where `<script id="data">` holds base64-encoded JSON with the field `API_V2_KEY`. Cache it in user defaults, refresh it in the background at most daily, and re-discover it immediately if a request is rejected. Do not hardcode the key in source.
- Use `contentfilter=low`, which is what the site itself uses and what he is used to seeing.
- Request only the formats needed via `media_filter` to keep responses small.
- Queries with punctuation and emoji work correctly here.

**Fallback: the page's embedded results.** If the JSON endpoint or key discovery fails, fetch `https://tenor.com/search/<query-with-dashes>-gifs` with a browser User-Agent and parse `<script id="store-cache">`: find the results structurally (the object with a `results` array whose items have `media_formats`) rather than by key. This path is slower (0.4–0.9 s, about 43 KB gzipped), gives one page only, returns many static and sticker items that need filtering, and mangles punctuation, so strip punctuation from the query on this path. The home page carries trending at `gifs.featured`.

**Result shape** (same on both paths): `id`, `h1_title`, `content_description`, `itemurl`, `tags`, `flags`, and `media_formats` with `dims`, `size` and `url` per format. Measured across a results page: `tinywebp` (about 200 px wide, animated, median 16 KB), `tinygif` (median 44 KB), `webp` (full size, animated), `gifpreview` (static PNG), `gif` and `mediumgif` (full GIFs; see sizes below). Previews are served from `media.tenor.com` and full GIFs from `media1.tenor.com`.

**Full GIFs are large.** On one results page `gif` was 1.3 MB at the median, 4.2 MB at the 90th percentile and 13.9 MB at the maximum. `mediumgif` is not reliably smaller (for the largest item it was 6.3 MB at higher resolution). Use the `size` fields to choose: take `gif` normally, and when it exceeds about 5 MB take whichever of `gif` and `mediumgif` is smaller.

Both paths are undocumented and will break someday. Design for that: isolate all Tenor knowledge in one type behind a provider protocol (`search(query, cursor)`, `trending(cursor)`), make failures surface as a clear in-panel error state rather than an empty grid or a crash, and make breakage detectable with one command (the live smoke test below). The provider protocol is also the seam where Giphy, Klipy and GetYarn go later. Be a polite client: one request per debounced query, cancel superseded requests, cache responses.

Infinite scroll through `pos` is in scope, since it is nearly free: load the next page as the selection or scroll position nears the end.

## Speed

Speed is the first requirement, so measure it rather than assuming it. Targets on this machine:

- Hotkey to visible, focused panel: under 100 ms. Keep the panel and its views alive between uses instead of rebuilding them.
- Last keystroke to first previews on screen: under about 700 ms on a normal connection, dominated by Tenor's response. Debounce around 150–200 ms. Cancel in-flight work when the query changes. Never show results for a stale query.
- A repeated query within the session: instant, from an in-memory cache.
- Return to GIF-on-clipboard: under about 300 ms when the GIF has been prefetched, which should be the common case. Prefetch the full GIF for the selected item once the selection has settled for about 150 ms (and for the first result when results arrive), and cancel the prefetch when the selection moves on, so that arrowing across a row does not pull tens of megabytes. If the download is still in flight when he presses Return, dismiss nothing silently: show progress in the panel and complete the copy when it lands, rather than failing or copying a preview. Large GIFs on a slow connection will exceed the target; that is acceptable as long as progress is visible.
- Scrolling a grid of animating previews stays smooth and memory stays bounded. Reuse cells and animate only visible cells. Decoded frames are expensive (one 200×150, 41-frame preview is about 5 MB decoded, so a fully decoded page of 50 would be about 245 MB): never hold decoded frames for the whole result set, only for what is on screen or about to be.

Use one shared `URLSession` with HTTP/2 connection reuse and a disk cache. Warm connections to `tenor.googleapis.com`, `media.tenor.com` and `media1.tenor.com` when the panel opens.

**Rendering previews is the main technical risk.** Fifty simultaneously animating images in AppKit is easy to get wrong. Spike it early and choose on measured results:

- Preferred: native `NSCollectionView` with cells that animate WebP previews via ImageIO. Verified during review: ImageIO on this OS decodes animated `tinywebp` with per-frame delays at about 0.5 ms per frame, and `CGAnimateImageDataWithBlock` delivers frames for both WebP and GIF. `NSImageView` will not animate WebP on its own, so the cell needs its own frame animator. `tinywebp` is only 200 px wide and will look soft on a Retina display at grid size; compare it against the full `webp` format (sharper, roughly 2.5 times the memory per frame) and pick what looks right within the memory budget.
- Acceptable fallback: a `WKWebView` that renders only the grid, with the search field, selection handling and actions staying native. WebKit animates many images efficiently, at the cost of a slower first show, so preload it at launch.

Record which approach you chose and the numbers behind it in the README's "How it works" section. Add lightweight timing instrumentation (hotkey to shown, query to first result, Return to copied) behind a `--timings` flag or debug log so the targets above can be checked.

## Design

The panel is a Spotlight/Raycast-style floating window: borderless, rounded, vibrancy material background, centered in the upper third of the screen that contains the mouse cursor, able to appear over full-screen apps, and it must not show a Dock icon. Roughly 720 pt wide; search field on top, justified-row grid below.

Panel focus behaviour was prototyped during review and this is the combination that works; use it as specified:

- An `NSPanel` created with the `.nonactivatingPanel` style mask at init, subclassed to return true from `canBecomeKey`. It becomes key and takes typing while the previous app stays frontmost, so nothing has to be restored on close. Without the override it never becomes key.
- Never call `NSApp.activate` to show the search panel. Activating makes focus stick to Zing after the panel closes, which breaks "⌘V pastes immediately". (Activating for the Settings window is fine.)
- Install a main menu containing a standard Edit menu, even though it is never visible. Without it ⌘A, ⌘V, ⌘X and ⌘Z do nothing in the search field.
- Behaviour over a real full-screen Space was not verified; set the collection behaviour for it (`canJoinAllSpaces`, `fullScreenAuxiliary`) and note in the report that it is untested.

The selection ring has to be obvious at a glance in both light and dark mode. Show placeholders with the right dimensions while previews load so the grid never reflows. Empty results, offline and parse-failure states each get a short, human message. A footer strip shows the key hints (↩ Copy · ⌘S Save · ⌘D Favorite), "via Tenor" attribution, and the Settings gear.

Use the `frontend-design:frontend-design` skill for the visual direction of the panel and the icon if you have it available. Take inspiration from how Hoot and Aux look and behave; they are the house style.

### Name and identity

- Name: **Zing**. Tagline: "The right GIF, right now."
- Bundle identifier `com.jimmymarsanico.Zing`, version 1.0.0, minimum macOS 13, `LSUIElement` true.
- App icon: a lightning bolt as the central mark, in a bold, playful treatment that sits well beside Hoot's owl and Aux's plug. Generate it programmatically with a `Scripts/make_icon.swift` as the sibling repos do, producing `assets/icon-master.png`, `assets/logo.png` and `Support/AppIcon.icns`.
- Menu bar glyph: a simple template image (bolt, or bolt in a rounded frame) that reads clearly at 18 pt in light and dark menu bars.

## Engineering

### Stack and layout

Mirror Hoot and Aux: a Swift Package with one executable target, AppKit with SwiftUI where convenient, zero third-party dependencies, global hotkey through Carbon `RegisterEventHotKey` (no Accessibility permission), ad-hoc code signing. Clone both repos for reference and reuse their patterns directly, in particular `Hotkey.swift`, `ShortcutRecorder.swift`, `HUD.swift`, `DevTools.swift`, `Scripts/build_app.sh`, `Scripts/package_dmg.sh`, the two GitHub workflows, `.gitignore`, `LICENSE` and the README structure.

```
zing/
  Package.swift
  Sources/Zing/...
  Tests/ZingTests/...        parsers, size policy and filename logic, using small saved JSON/HTML fixtures
  Support/Info.plist, AppIcon.icns
  Scripts/build_app.sh, package_dmg.sh, make_icon.swift, test.sh, install.sh
  assets/
  .github/workflows/ci.yml, release.yml
  README.md, LICENSE, .gitignore
  docs/BUILD_BRIEF.md        this file; keep it in the repo
```

`Tests/`, `test.sh` and `install.sh` (build, copy to /Applications, relaunch) are additions the siblings do not have.

### Environment facts

- Machine: Apple Silicon M1, macOS 27.2.1.
- **The Xcode license has not been re-accepted since the OS update, so the default toolchain refuses to run** (`swift`, `python3`, `git` shims under Xcode may all print a license error). Accepting it needs `sudo`, which you do not have. Work around it by exporting `DEVELOPER_DIR=/Library/Developer/CommandLineTools` in every shell command; with that set, Swift 6.3.3 builds Aux cleanly. Bake the same fallback into `Scripts/build_app.sh` and `install.sh` so they work on this machine as it is. Universal builds are unavailable with Command Line Tools alone; the sibling build script already falls back to native arm64, which is fine.
- XCTest is not available under Command Line Tools (`no such module 'XCTest'`). Swift Testing works, but only with extra flags: `-Xswiftc -F -Xswiftc <CLT>/Library/Developer/Frameworks`, `-Xswiftc -plugin-path -Xswiftc <CLT>/usr/lib/swift/host/plugins/testing`, and matching `-Xlinker -F` and `-Xlinker -rpath` flags for that Frameworks directory and for `<CLT>/Library/Developer/usr/lib`. Write tests with Swift Testing and add `Scripts/test.sh`, which adds those flags only when the active developer directory is Command Line Tools and otherwise runs plain `swift test`. This configuration emits one linker warning about macOS 13 versus 14; that warning is exempt from the no-warnings bar.
- `node` is available for scripting; `python3` needs the `DEVELOPER_DIR` override; `ffmpeg` and `gifsicle` are not installed and should not be needed.
- `gh` is authenticated as `jimmymarsanico` with `repo` and `workflow` scopes.
- Git identity is already configured globally. Commit with it as it is; never pass `-c user.email` or otherwise override the author.
- No code-signing identities exist; sign ad hoc (`codesign --force --sign -`).

### Self-test hooks

Follow the siblings' `DevTools.swift` pattern so the app can be verified from the command line without a human. A Carbon hotkey cannot be pressed by an agent, and `RegisterEventHotKey` reports success even when another app already holds the combination, so "the hotkey registered" proves nothing; these hooks are how behaviour is actually exercised.

- `Zing --smoke-test`: offline. Parses the bundled fixtures, checks the size policy and filename logic, and runs the clipboard contract check against a fixture GIF. This is what CI and the release workflow run, so a Tenor outage or a blocked datacenter IP can never stop a release. Where no pasteboard is available, degrade the way Aux's smoke test does for missing audio devices.
- `Zing --smoke-test --live`: adds key discovery, a live search and a live trending call (asserting a healthy number of animated results with usable URLs), a second page via `pos`, the HTML fallback path, and a real download followed by the clipboard contract check. Run this locally before every hand-off.
- `Zing --toggle`: asks the running instance to show or hide the panel through the same code path as the hotkey (a distributed notification is enough). Use it for the hotkey-to-shown timing.
- `Zing --timings [query]`: prints the measured timings named in the Speed section.
- `Zing --dump-icons <dir>`: renders the menu bar glyph and app icon to PNGs.
- `Zing --snapshot <dir> [query] [--dark]`: renders the panel in a given state to a PNG offscreen with `cacheDisplay(in:to:)`, which works on a never-shown window and needs no Screen Recording permission (`layer.render(in:)` does not work for this). Vibrancy renders as flat opaque grey in these snapshots, so real contrast will differ; tell the UX reviewer that, and choose text and selection colours that hold up over both light and dark backdrops rather than tuning them to the snapshot.

All of these must leave Jimmy's state alone: they use a separate defaults suite and separate recents/favorites storage, any use of the real clipboard saves and restores its previous contents, and Save is tested against a temporary directory rather than the Desktop. At hand-off the installed app must be in true first-run state, with no test recents or favorites.

### Quality bar

- No crashes or hangs with no network, slow network, zero results, emoji or punctuation in queries, very long queries, or rapid typing.
- All networking and decoding off the main thread; the UI never blocks.
- Builds with no warnings.
- Cache directory bounded (for example 200 MB or 7 days, whichever comes first).
- No telemetry, no accounts, no data leaves the machine except requests to Tenor.

## Delivery process

Work in `~/Projects/zing`. Commit in logical steps as you go, with messages ending in the line `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.

1. **Spike** the two risks first: parsing live Tenor results, and the clipboard contract. Then the preview-rendering decision.
2. **Build** the app to the spec above.
3. **Create the GitHub repo** `jimmymarsanico/zing` as **private**, with a description in the sibling style, and push `main`. Making it public is Jimmy's call (the app leans on Tenor's own web key, and he should decide whether to publish that). While it is private the README's badges and download link only work for him; write the README for the public case anyway and say in the report that it is one `gh repo edit --visibility public` away.
4. **Code review.** Spawn a fresh agent to review the full codebase for correctness, concurrency and main-thread issues, memory growth, error handling, and fidelity to this brief. Give it the code and this brief, not your own opinion of the code. Fix what it finds that is real; note what you decline and why.
5. **UX review.** Spawn a fresh agent to review the experience from `--snapshot` output in light and dark mode across states (empty, results, selection, loading, error), plus the README and first-run flow, judged against the speed and sharing goals in this brief. Fix what is real.
6. **Re-verify** after fixes: clean build, smoke test, timings, snapshots.
7. **Release.** Tag `v1.0.0`, publish a GitHub release, confirm the release workflow attaches the DMG, and confirm CI is green. If a workflow fails, fix it.
8. **Install locally.** This step matters more than the release: if time or trouble forces a choice, an installed, running, locally verified app comes before a green release workflow. Copy the built app to `/Applications/Zing.app` (clear quarantine attributes), launch it, confirm the process is running, and confirm `--toggle` shows the panel on the installed build. Leave launch at login off. Do not remove or modify GIF Keyboard.
9. **Final push.** `main` on GitHub matches the installed build.

### README

Follow Aux's README structure: logo, tagline, badges, what it is, features, install (DMG from releases, the unsigned-app "Open Anyway" / `xattr -cr` note), usage with a keyboard shortcut table, how it works (including the Tenor page-parsing approach and its fragility, stated honestly), build from source (mentioning the `DEVELOPER_DIR` note for machines with Command Line Tools only), roadmap (more providers, Tenor favorites sync, auto-paste), license. Include at least one real screenshot of the panel generated from `--snapshot`.

### Boundaries

- Do not send messages or post content through any app, and do not use `sudo`.
- Do not touch other projects in `~/Projects` or other apps in `/Applications`.
- Save to Desktop will raise a one-time macOS folder-access prompt the first time Jimmy uses it, and again after any rebuild, because the app is ad-hoc signed. Do not trigger it yourself; mention it in the report.
- Tenor content is third-party media; the repo should contain no downloaded GIFs except what is needed as a small test fixture, and the README screenshot.

## What to report back

When finished, report: the repo URL and release URL; where the app is installed and whether it is running; the hotkey; measured timings against the targets; the preview-rendering approach chosen and why; the exact pasteboard types a copy produces; whether the JSON endpoint or the fallback is in use; what each review found and what was changed; anything that does not work or was cut, stated plainly; and anything Jimmy needs to do by hand on first use.
