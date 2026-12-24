# Changelog

All notable changes to Monarch are listed here. Versions follow [semantic versioning](https://semver.org).

## [Unreleased]

## [0.1.6] - 2026-12-24

### Fixed
- ⌘Tab order after closing the lid with a monitor connected: apps don't answer while the Mac goes to sleep, so Monarch kept old positions for the monitor's windows and left them out of the recently used order (or showed them on a hidden workspace). Windows are read again after wake and unlock, and a window you pick always counts as recently used.
- ⌘Tab order with several windows of one app: bringing an app forward by clicking one of its windows no longer counts the window it had focused before as just used.
- A monitor unplugged as the Mac went to sleep gets all its windows and its workspace back when it returns, not only those that were on hidden workspaces.

### Changed
- The ⌘Tab panel, workspace HUD, snap preview and notices draw in sRGB, which needs fewer color conversions.
- Less memory for screenshots: pixelating a region and sending a shot to Monarch OCR no longer make an extra full-size copy.
- Less memory after App Exposé or the ⌘Tab panel closes: their windows' drawing surfaces are really released (8 MB for App Exposé on a 1920 × 1080 display).
- Less work: opening ⌘Tab, the overview or App Exposé checks for closed windows without reading every window's details; parked pinned windows aren't looked up four times a second; software dimming alone wakes Monarch every 2 s instead of twice a second.

## [0.1.5] - 2026-12-23

### Changed
- Screenshot toolbar: the actions have single keys. T selects the text on the shot (was ⌘⇧T), O copies all its text (was ⌘T), C copies, S saves, P pins, J starts a scrolling capture; the ⌘ keys still work. To make room, the text tool moves to I, the pen to D and the ellipse to E.

## [0.1.4] - 2026-12-23

### Changed
- Monarch OCR, the shared text reader, stays running while Monarch or Monarch Shot is open instead of quitting after half an hour without a read, and each app starts it at launch. The text model stays loaded, so a read after a long pause doesn't wait for macOS to load or compile it again.
- Monarch OCR exits (after the read in progress) when macOS is critically short of memory, when an update replaces the app it runs from, or when a newer app speaks a newer protocol; an older app gets an error instead, so two versions don't take turns restarting it.

## [0.1.3] - 2026-12-22

### Changed
- README, website and Homebrew tap: how to change Monarch Shot's keys in its Keyboard Shortcuts window. The apps are the same as 0.1.2.

## [0.1.2] - 2026-12-22

### Added
- Monarch Shot: a Keyboard Shortcuts window in its menu to change, clear or reset each screenshot key.

### Changed
- Settings window: each group (Focus, Workspaces, Windows, General) sits in its own box, and the gap sliders and terminal field line up in one label column.

## [0.1.1] - 2026-12-22

### Added
- **Monarch Shot and Monarch Displays:** the screenshot tool and the display brightness controls as small menu bar apps of their own, for use without the window manager. Same code as in Monarch (now the ShotKit and DisplaysKit libraries); while Monarch runs they leave the menu bar and let it handle the keys and displays, and take over again when it quits. Each has Launch at Login, its own log and its own settings.
- App icons for all three apps.
- `scripts/build-app.sh --app shot|displays` and `--all`.
- **Homebrew tap of its own:** the casks moved to [pankaj1980patel/homebrew-monarch](https://github.com/pankaj1980patel/homebrew-monarch), so `brew install --cask pankaj1980patel/monarch/monarch` (or `monarch-shot`, `monarch-displays`) works without a `brew tap` with a URL first. Homebrew 7 needs `brew trust pankaj1980patel/monarch` once.
- Apps installed with Homebrew open without macOS's "could not verify" warning (the casks clear the download mark, as the apps aren't notarized yet); manual downloads use **Open Anyway** in Privacy & Security.
- **Monarch OCR, one text reader for Monarch and Monarch Shot:** a background helper app inside both that stays running between reads (it quits after half an hour idle). macOS compiles its text model once for both apps instead of once per app, and a read is a socket round trip (about 0.1 s) instead of a new process. Reads are one at a time; a failed read gets a fresh helper.
- **Quick read first:** when the accurate read is slow (macOS compiling its text model), Vision's fast model reads the shot in a separate process in about 0.1 s and its text is copied or shown at once; the accurate text replaces it when ready (on the clipboard only if nothing else was copied in between).

### Changed
- App Exposé: cards are sorted by workspace (most recent first within one, minimized last); the selection still starts on the window used before the current one.
- **Settings are in `config.jsonc`** (JSON with comments, read as JSON5; it replaces `config.json`, which isn't read any more), written with every setting in it: the ones you use are normal entries, the rest are commented out (`//`) with their default, and a comment above each lists what it accepts. `"bindings"` lists every action with its default key. Errors name the line; NaN and Infinity are refused. Monarch's own writes (Settings, Shortcuts, menu toggles) change only the entries they set, so your comments and layout stay; the previous file is kept as `config.jsonc.bak`, and a symlinked `config.jsonc` stays a symlink.
- **New default shortcuts that fit one hand** (thumb on ⌥). ⌥ places the window, ⌥⇧ uses the other screen, ⌃⌥ focuses, ⌃⌥⇧ swaps, ⌥⌘ steps through workspaces. I O P / K L ; / , . / map to the screen: ⌥ K / ; / O / . snap left / right / top / bottom and repeat through ½ → ⅓ → ⅔ (top and bottom now cycle too), ⌥ I / P / , / / take the corners, ⌥ L maximizes and centers a maximized window, ⌥ F fills, ⌥ G jumps to the other display. Next / previous workspace is ⌥⌘ Tab / ⌥⌘⇧ Tab, the overview ⌥⌘ Space, the scratchpad ⌥ \` / ⌥⇧ \`, bring back all ⌥⇧ R, the shortcut sheet ⌥ ? (⌥⇧ /). ⌃⌥⇧ 0 now sends all windows to workspace 10. Keys set in `bindings` still win.
- No default key any more for: center (⌥ L does it), the left / right thirds and two-thirds (repeat ⌥ K / ;; the center third keeps ⌃⌥ F), the second "bring back all" key ⌃⌥⌘ A (a macOS shortcut uses it on some Macs) and the terminal actions (iTerm's own hotkey). ⌃⌘ F goes back to macOS full screen and ⌥ Space stays free.
- The switcher waits for the modifier that opened it (⌘, ⌥ or ⌃) to be let go, so `switcher.workspaceNext` works on ⌥ Tab.
- ⌘ \` / ⌘⇧ \` are macOS's again (next window of the same app): the this-workspace switcher has no default key. Give `switcher.workspaceNext` / `switcher.workspacePrevious` one in `bindings` to use it.
- The shortcut sheet starts with a short "How the keys work" legend while the default keys are in use.

### Added
- **Screenshots** (⌘⇧ X, `screenshot.region`): select a region or click a window, annotate it (arrow, rectangle, highlight, ellipse, line, pen, text, numbered steps, pixelate, blur; undo), then copy (↩), save (⌘S), pin (⌘P), copy its text (⌘T) or select just part of it right on the shot (⌘⇧T, Live Text style). Text is read in a short-lived helper process, so Vision never stays in Monarch's memory. A magnifier with the color under the cursor while selecting, a thumbnail afterwards. Also `screenshot.window`, `screenshot.screen` (to the clipboard), `screenshot.text` (⌘⇧ 1: OCR, QR codes), `screenshot.scroll` (stitched scrolling capture, with auto-scroll) and `screenshot.pin` (a region floating above every window), all in the menu's Screenshot submenu. The overlay is made ahead of time and shows at once; the clipboard image is encoded only when pasted. Settings: `screenshotFolder`, `screenshotFormat` (png, jpeg, heic), `screenshotThumbnail`, `screenshotCopyOnSelect`.
- **Display brightness in the menu bar menu**: a slider for every connected display, and **Auto Brightness (follow the Mac)**, which makes every other display follow the level macOS's auto brightness sets on the built-in screen (or an Apple display), each with its own offset learned from its slider. The built-in screen and Apple displays use macOS's brightness; monitors that answer DDC/CI get their backlight changed (Apple silicon); every other monitor is dimmed in software through its gamma table (never below 15%; restored when Monarch quits; dimmed again after sleep or a color reset). Levels are kept across restarts. The menu warns when MonitorControl is running too. On a Touch Bar, a ☀ button in the Control Strip opens the sliders and Auto over any app (`touchBarBrightness`).
- **Pin a window** (⌃⌥ P on its workspace, ⌥⌘ P on every workspace; `workspace.pin`, `workspace.pinGlobal`; again to unpin), or right-click its title bar for the same choices. While another app is in front, a live copy of the pinned window floats above everything in its place (macOS lets no app keep another app's real window on top; approach from WindowPin). Resting the mouse on the copy (a fifth of a second) or clicking it brings the real window forward; keys stay with the app in front. The copy needs Screen Recording permission. Pinned on every workspace, a switch leaves it on screen; sending it to one workspace (⌥⇧ N, or dropping it on one in the overview) keeps it pinned on that one only.
- **Auto-arrange (⌥⇧ [, `workspace.autoArrange`)**: every app on the screen under the mouse onto a workspace of its kind. App rules decide first (their `workspace`); other apps are grouped as browsers, code, chat, docs, media or other onto the workspaces no rule claims, and a group joins a rule for an app of its kind. The screen stays on its workspace; minimized, full-screen, scratchpad and ignored windows stay put. Pressing it again changes nothing.
- Overview: type to search windows by app, title or workspace; the first match is selected, so ↩ goes there. Esc clears the search.
- Overview: a card with more windows than fit scrolls (mouse wheel or two fingers over it, or ↓ on its last row / ↑ on its first), so every window on it can be reached.
- **App Exposé of Monarch's own** (⌥⇧⌘ Space, and the three-finger swipe ↓): every window of the focused app as live pictures in rows, like macOS's, with title and location underneath, including windows on hidden workspaces, on other displays, minimized windows and those of a hidden app. Picking one goes there (shows its workspace, or un-minimizes it). Arrows, ↩, 1–9, ⇥ for the next app, ⌘W / ⌘M, Esc; type to search the windows' titles. The pictures need Screen Recording permission (press ⌘S in App Exposé to allow it; `appExposePreviews: false` turns them off); without it each window shows its app's icon. `gestures.appExpose: "dock"` keeps macOS's App Exposé on the swipe.
- **Shortcuts…** window (menu bar, or Settings): click an action's key and press the new one; Esc cancels, ⌫ removes, ↺ restores the default. Keys another action uses are refused. Picked keys stay put whatever `keyGrid` says, so both hands can be mixed.
- The config file now holds only the keys that differ from the defaults (new files, and whenever Monarch writes the whole file), so a change of defaults or of `keyGrid` reaches every other action.
- `keyGrid` setting: `"right"` (default, I O P / K L ; / , . /), `"left"` (Q W E / A S D / Z X C), or `"both"`.
- `fullScreen` setting: `"fill"` turns macOS full screen into Monarch's fill (⌥ F), so the window stays on its workspace, in ⌘ Tab and the overview. Off (`"native"`) by default.
- `hyper` (⌃⌥⌘⇧) and `meh` (⌃⌥⇧) in shortcuts, e.g. `"appShortcuts": {"hyper+s": "com.apple.Safari"}`.
- Windows in native macOS full screen stay with the workspace they were on: the overview lists them on that workspace's card, the switcher shows that workspace, ⌥⇧ N moves them to another one, and leaving full screen while another workspace shows puts them back on theirs. Auto focus no longer picks a desktop window on a screen that's showing a full-screen window.
- The ⌘Tab switcher shows a VS Code (or Cursor, VSCodium) window's folder under its icon, with the rest of its title below.
- App shortcuts: `appShortcuts` maps a key to an app it opens or brings forward, e.g. `{"alt+cmd+c": "com.apple.calculator"}`. They're listed under "Apps" on the shortcut sheet.
- ⌘W and ⌘Q in the ⌘Tab switcher close the selected window and quit its app, without closing the switcher.
- `monarch` command line: `monarch <action>` (any action but the ⌘Tab switcher's, which needs ⌘ held), `list`, `status`, `reload`, `--help`, over a private Unix socket; the Homebrew cask installs it on your PATH.
- **Settings…** window for the common settings, with Edit config.jsonc and Reload buttons.
- `gaps` setting (`outer`, `inner`, 0–100 pt) for snapping, tiling and centering.
- ⌃⌥ = / ⌃⌥ - grow and shrink the focused window; `window.nudge.*` actions (no default key) move it 40 pt.
- ⌃⌥⇧ K / ; / O / . swap the focused window with its neighbour.
- `dragToSnap` setting: drag a window to a screen edge or corner to snap it, with a preview.
- `appRules` setting: send the new windows of an app to a workspace and display (`display`: main, builtin, external, left, right, a number or a name), or mark an app `ignore` so Monarch never parks, sends, gathers or tiles its windows (they stay on every workspace).
- Scratchpad: ⌥⇧ \` marks the focused window, ⌥ \` shows it centered on the current display and workspace, hides it, or focuses it. Optional `scratchpadApp` bundle id for when no window is marked.
- ⌥ Tab goes back to the workspace the display showed before (and again to return); ⌥⌘ Tab / ⌥⌘⇧ Tab step to the next / previous workspace like the four-finger swipe.
- `followOnSend` setting, and `workspace.moveFollow.1`…`10` actions (no default key): send the focused window to workspace N and switch there with it.
- `workspaceNames` setting: short names (up to 12 characters) for workspaces, shown in the menu bar for the active workspace, in the workspace HUD, on overview cards and to VoiceOver.
- A tenth workspace per display, on the 0 key: ⌥ 0 shows it, ⌥⇧ 0 sends the focused window there, and 0 switches to it in the overview. ⌃⌥⇧ 0 sends every window there.
- ⌃⇧ 1…9, 0 gathers every window of the focused app, from any workspace or display, onto workspace N of the focused window's display.
- A log at `~/Library/Logs/Monarch/monarch.log`, and **Save Diagnostics Report…** and **Open Log Folder** in the menu.
- MIT license, contributing guide, issue templates.
- Guide for people coming from Rectangle, AeroSpace, yabai and Hammerspoon.
- Homebrew cask (`brew install --cask pankaj1980patel/monarch/monarch`).
- `scripts/build-app.sh --release`: universal (Apple silicon + Intel) build packaged as a zip, with optional Developer ID signing and notarization.

### Removed
- The Hammerspoon integration: the handoff notifications, the command bridge, the one-time import of Hammerspoon's saved workspaces and gesture settings, and the mirroring of `workspaces.json`. Existing `workspaces.json` files still load. The menu item "Monarch Enabled" is now "Shortcuts Enabled" (off pauses all of Monarch's shortcuts; the `snappingEnabled` setting is unchanged).

### Fixed
- Overview: ↓ / ↑ at the edge of a scrolling card goes to the next window in one press (it took two).
- Launch at Login no longer switches itself off. Re-registering the login agent after a rebuild unregisters it and registers it again a second later; a quit in that second (a rebuild's restart) left it off for good. Monarch now marks a repair that was cut off, and the next copy you open (or `build-app.sh`) finishes it; Launch at Login switched off, in Monarch or in Login Items, stays off. Every register and unregister is logged.
- Pinned windows: clicking or resting on the copy no longer makes it flash back before the real window comes forward; sending a window pinned on every workspace to one removes its copy at once; without Screen Recording, pinning says both what it did and what to allow.
- App Exposé: 0 with nothing typed beeps instead of searching for "0".
- Overview and App Exposé: once you've typed in the search, digits go into it, so "workspace 2" can be found (⇧ digit still sends the window).
- App Exposé: ⌘⇧W / ⌘⇧M / ⌘⇧A / ⌘⇧S no longer act like ⌘W / ⌘M / ⌘A / ⌘S; a window hidden by the search before its picture arrived keeps its picture; an app with too many windows no longer closes the overview or switcher first.
- Auto-arrange leaves parked windows of hidden apps and full-screen windows alone.
- A typo in a `gestures` word setting (`trigger`, `appExpose`, `thumbArea`, `thumbCorners`) falls back to its default instead of making the whole config.jsonc unreadable.
- Unplugging a display no longer resets every display to workspace 1 and brings every parked window back: only that display's windows move onto the remaining one, and the other displays keep their workspaces. Plugging the same display back restores its workspaces, windows and scratchpad. A resolution change or rearrangement keeps all state.
- Switcher shows a hidden scratchpad window as "scratchpad" instead of workspace 0. App rules now also apply to the first window of an app launched while Monarch is running.
- Holding a shortcut no longer repeats it: holding ⌥ Tab used to flip between workspaces many times a second. Only the ⌘Tab switcher, nudge, grow / shrink and directional focus repeat while held.
- After a display is plugged in or unplugged, Monarch reads every window's position again, so a window macOS moved while its app was busy isn't counted on the wrong screen (crossing screens raised another window over it).
- A display that comes back without a name (after a reconnect) is named again a moment later.
- The overview shows a VS Code window by its folder name alone. The log says what started each workspace switch, and which window auto focus picked on crossing screens.

## [0.1.0] - 2026-11-25

First release.

### Added
- Window snapping: halves, thirds, two-thirds, quarters, center, maximize, with ½ → ⅓ → ⅔ cycling, and a full-window toggle.
- Arrange: tile the top N windows of the screen under the mouse.
- Auto focus: cross-display focus, optional same-app hover focus, directional focus.
- ⌘Tab window switcher that raises only the picked window; ⌘\` within the current workspace.
- Nine workspaces per display without macOS Spaces, kept across restarts.
- Overview with drag and drop between workspaces and displays.
- Trackpad gestures: four-finger workspace switching, three-finger overview and App Exposé, resting thumb rejection, scroll blocking during swipes.
- Shortcut sheet, gesture status, `config.json` checked before it's applied, Launch at Login with crash restart.

[Unreleased]: https://github.com/pankaj1980patel/monarch/compare/v0.1.6...HEAD
[0.1.6]: https://github.com/pankaj1980patel/monarch/compare/v0.1.5...v0.1.6
[0.1.5]: https://github.com/pankaj1980patel/monarch/compare/v0.1.4...v0.1.5
[0.1.4]: https://github.com/pankaj1980patel/monarch/compare/v0.1.3...v0.1.4
[0.1.3]: https://github.com/pankaj1980patel/monarch/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/pankaj1980patel/monarch/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/pankaj1980patel/monarch/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/pankaj1980patel/monarch/releases/tag/v0.1.0
