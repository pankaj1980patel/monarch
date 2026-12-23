# Monarch: a lightweight window manager for macOS

[![Latest release](https://img.shields.io/github/v/release/pankaj1980patel/monarch)](https://github.com/pankaj1980patel/monarch/releases/latest) [![macOS 15+](https://img.shields.io/badge/macOS-15%2B-blue)](#install) [![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE) [![Swift 6](https://img.shields.io/badge/Swift-6-orange)](Package.swift)

**Monarch is a free, open-source, native window manager for macOS.** It lives in the menu bar and gives you keyboard window snapping, ten virtual workspaces per display, a ⌘Tab switcher that switches *windows* (not apps), a Mission Control–style overview, mouse-follows-focus, and three- and four-finger trackpad gestures. It's written in Swift 6 and AppKit and has no dependencies. Only Accessibility is required; Screen Recording is optional, for live window previews in App Exposé and the floating copy of a pinned window.

If you're looking for an alternative to Rectangle, Magnet, Amethyst, yabai, AeroSpace or a Hammerspoon window setup, and you want workspaces that don't use macOS Spaces, Monarch is built for that.

![Monarch overview: each workspace shown as a card listing its windows, with a "+" card for the next empty workspace](docs/images/overview.png)

*The overview (⌥⌘ Space, or swipe up with three fingers). This image uses sample windows. Regenerate it with `Monarch --render-overview-demo docs/images/overview.png`.*

**Contents:** [Features](#features) · [Install](#install) · [Quick start](#quick-start-your-first-5-minutes) · [Shortcuts](#keyboard-shortcuts) · [Gestures](#trackpad-gestures) · [Configuration](#configuration) · [Troubleshooting](#troubleshooting) · [FAQ](#faq) · [Build from source](#build-from-source) · [Design](#design-and-architecture)

## Features

| Feature | What it does |
|---|---|
| **Window snapping** | Halves, quarters, thirds, two-thirds, center and maximize from the keyboard. Pressing ⌥ K again steps through ½ → ⅓ → ⅔. |
| **Tiling on demand** | ⌃⌥⌘ 1…9 tiles the top N windows on the screen under the mouse. ⌃⌥⌘ 0 tiles all of them. |
| **Workspaces without Spaces** | Each display has ten workspaces of its own (on keys 1–9 and 0), like i3. Switching is instant: no Spaces animation, and System Settings stays as it is. Windows come back exactly where you left them, even after a restart. |
| **Overview** | A Mission Control–style view of every workspace on every display. Drag windows between workspaces, or do everything from the keyboard. |
| **App Exposé** | Every window of the focused app as cards, from every workspace and display, minimized ones too. Pick one and Monarch takes you there. ⇥ steps to the next app. |
| **Window switcher** | ⌘Tab lists every window (most recently used first) and raises only the window you pick. ⌘\` does the same for the current workspace. |
| **Auto focus** | Move the mouse to another display and the window you last used there gets focus. Optional: hovering over a window of the same app focuses it. |
| **Directional focus** | Focus the window to the left, right, above or below. |
| **Multi-monitor** | Send windows between displays, jump to the other display, and fill a screen without macOS full screen, so the other display stays usable. |
| **Screenshots** | ⌘⇧ X: select a region or click a window, annotate, then copy, save or pin it. Also copy text from the screen (OCR, QR codes), scrolling captures, and shots pinned above every window. |
| **Display brightness** | A slider per connected display in the menu bar menu, and **Auto Brightness** that makes every display follow the Mac's own auto brightness. |
| **Trackpad gestures** | Swipe with four fingers to change workspace. Swipe up with three for the overview, down with three for App Exposé. A resting thumb or palm is ignored. |
| **Plain-text config** | One JSON file. Every shortcut can be changed or turned off. The file is checked before it's applied, so a typo never breaks your setup. |

### Just the screenshots, or just the brightness

Two of those features also come as small apps of their own, for when you don't want a window manager:

| App | What it is | Needs |
|---|---|---|
| **Monarch Shot** | The screenshot tool: ⌘⇧ X region or window, annotate, copy, save, pin; ⌘⇧ 1 copies text (OCR) or a QR code; scrolling captures. Its menu has every capture mode and its settings (save folder, PNG / JPEG / HEIC, thumbnail, copy on select). | Screen Recording (plus Accessibility for a scrolling capture's ⌘↩ and Auto-scroll) |
| **Monarch Displays** | A brightness slider per display (macOS, DDC or software dimming), Auto Brightness that follows the Mac, and a ☀ button on the Touch Bar. | Nothing |

They're the same code as in Monarch, so you never need them next to it: while Monarch runs, they leave the menu bar and let Monarch handle the keys and the displays, and they take over again when Monarch quits. Each has Launch at Login in its menu. Monarch and Monarch Shot read text with one shared helper, so macOS prepares its text model once for both (see [Reading text](#reading-text)). Monarch Shot's keys are changed in **Keyboard Shortcuts…** in its menu: click a key and press the new one (Esc cancels, ⌫ clears it, ↺ goes back to the default). Region and text start on ⌘⇧ X and ⌘⇧ 1; window, screen, scroll and pin have no key until you give them one.

### Reading text

⌘⇧ 1 (copy the text) and T in the screenshot toolbar (select it on the shot) read text with Apple's Vision, never inside the app itself: a small background helper, **Monarch OCR** (`Monarch OCR.app` inside Monarch and Monarch Shot), does it for both apps.

- **One text model for both apps.** macOS compiles its accurate text model for each app that uses it: about half a minute on a busy Mac, again after each macOS update, and the result is kept in that app's cache folder. With one helper it is compiled and kept once (`~/Library/Caches/dev.monarch.OCR`), whichever app reads first. After an update (of the app or of macOS), each app reads a line of sample text in the background 15 s after launch, so that wait usually happens before you need it.
- **Stays running between reads.** A read is a round trip to the helper (about 0.1 s for a line of text). The helper uses 20 to 60 MB and stays running while Monarch or Monarch Shot is open, so the model stays loaded; each app starts it at launch, and it quits a couple of minutes after both have quit. It also steps aside when macOS is critically short of memory, after an update replaces its app, or when a newer app asks it for a newer protocol; the next read starts a fresh one.
- **A quick read first.** When the accurate read takes longer than 0.8 s (macOS compiling the model), Vision's fast model reads the shot in a separate process in about a tenth of a second, even while the compile runs. Its text is copied or shown at once, marked "quick read: checking it…", and the accurate text replaces it when it arrives. The clipboard is replaced only if you haven't copied something else since, and text you've already selected on the shot stays put.
- **One read at a time, and it can't get stuck.** Reads wait in line (two compiles at once are what made reads fail), a read that takes more than two minutes stops the helper, and after a failed read the helper exits so the next read gets a fresh one.
- The helper talks to the apps over a socket in `~/Library/Application Support/Monarch OCR/` (folder `700`, socket `600`) and answers only your own user's apps. It has no network access and keeps nothing on disk but the compiled model. It logs to `~/Library/Logs/Monarch OCR/monarch-ocr.log`.

### Built to stay out of the way

- **Event-driven, no polling:** Carbon hotkeys, Accessibility observers and a listen-only mouse tap. Monarch uses no CPU while you aren't doing anything. The one exception: while Auto Brightness is on, or a display is dimmed in software, Monarch reads the built-in screen's brightness (and checks the dimmed display's colors) twice a second.
- **A frozen app can't freeze Monarch:** each app gets its own Accessibility queue with a 0.25 s timeout.
- **Privacy:** no network access. Only Accessibility is needed. Two things capture windows, both optional and both needing Screen Recording: App Exposé's live window previews (taken only while App Exposé opens, kept only in memory, never saved to disk, and can be turned off with `appExposePreviews`), and the live copy of a pinned window while another app is in front (shown, never stored).
- **Fails safe:** private APIs (MultitouchSupport, SkyLight focus, Dock notifications) are loaded at runtime and checked. If one is missing on your macOS version, only that feature turns off.
- **Starts at login and restarts if it crashes,** through a launch agent inside the app bundle.

## Install

### With Homebrew

Trust the tap once (Homebrew 7 and later load casks only from taps you trust; older Homebrew has no `brew trust`, so skip that line):

```sh
brew trust pankaj1980patel/monarch
```

Then install any of the three:

```sh
brew install --cask pankaj1980patel/monarch/monarch            # Monarch: window manager, with screenshots and brightness
brew install --cask pankaj1980patel/monarch/monarch-shot       # Monarch Shot: just the screenshots
brew install --cask pankaj1980patel/monarch/monarch-displays   # Monarch Displays: just the brightness
```

Use the full name: Homebrew's own `monarch` cask is a different app (a Spotlight-style launcher). The casks are in [pankaj1980patel/homebrew-monarch](https://github.com/pankaj1980patel/homebrew-monarch), which Homebrew adds by itself.

| Cask | App | Permission to allow |
|---|---|---|
| `monarch` | Monarch: window manager, with screenshots and display brightness built in | Accessibility |
| `monarch-shot` | Monarch Shot: screenshots (annotate, pin, copy text, scrolling capture) | Screen & System Audio Recording |
| `monarch-displays` | Monarch Displays: brightness sliders for every display, and Auto Brightness | None |

Monarch already includes screenshots and brightness. Monarch Shot and Monarch Displays are for when you don't want the window manager (see [above](#just-the-screenshots-or-just-the-brightness)); if you install them next to Monarch, they stay out of the way while Monarch runs.

Allow each permission in System Settings → Privacy & Security (for Monarch, step 3 below). Apps installed with Homebrew open without macOS's "could not verify" warning: they aren't notarized by Apple yet, so the casks clear the "downloaded from the internet" mark that warning checks.

To update:

```sh
brew upgrade --cask pankaj1980patel/monarch/monarch pankaj1980patel/monarch/monarch-shot pankaj1980patel/monarch/monarch-displays
```

(`brew upgrade --cask` with no names updates every cask you have.)

To uninstall (see [Uninstall](#uninstall) for removing an app without Homebrew):

```sh
brew uninstall --cask pankaj1980patel/monarch/monarch
brew uninstall --cask pankaj1980patel/monarch/monarch-shot
brew uninstall --cask pankaj1980patel/monarch/monarch-displays
```

Add `--zap` to also delete the app's settings, caches and logs (for Monarch that includes your `config.jsonc`):

```sh
brew uninstall --cask --zap pankaj1980patel/monarch/monarch
brew uninstall --cask --zap pankaj1980patel/monarch/monarch-shot
brew uninstall --cask --zap pankaj1980patel/monarch/monarch-displays
```

Then, if you want the tap gone too:

```sh
brew untrust pankaj1980patel/monarch
brew untap pankaj1980patel/monarch
```

### Manual download

**[Download the latest release](https://github.com/pankaj1980patel/monarch/releases/latest)** (current version: [Monarch 0.1.5](https://github.com/pankaj1980patel/monarch/releases/download/v0.1.5/Monarch-0.1.5.zip)).

**Requirements:** macOS 15 Sequoia or later on an Apple silicon Mac. The release zip is universal (Apple silicon and Intel).

1. Unzip the download and move `Monarch.app` to `/Applications` or `~/Applications`.
2. The app isn't notarized by Apple yet, so the first time you open it macOS says it "could not verify" Monarch. Click **Done**, then **Open Anyway** in **System Settings → Privacy & Security** (on macOS 15, right-click → Open no longer skips this). Or run this once instead (with `Monarch Shot.app` or `Monarch Displays.app` for the others):
   ```sh
   xattr -dr com.apple.quarantine /Applications/Monarch.app
   ```
3. When asked, allow Monarch in **System Settings → Privacy & Security → Accessibility**. Monarch can't move or focus windows without it.
4. Optional: in the Monarch menu bar menu, turn on **Launch at Login (restarts after a crash)**.

### Uninstall

Installed with Homebrew: see the `brew uninstall` commands [above](#with-homebrew).

Without Homebrew: turn off **Launch at Login** in the app's menu bar menu, quit it, and move it from Applications to the Bin. To delete its files as well:

```sh
# Monarch
rm -rf ~/Library/Application\ Support/Monarch ~/Library/Caches/dev.monarch.Monarch ~/Library/Logs/Monarch
defaults delete dev.monarch.Monarch
sudo rm -f /usr/local/bin/monarch /opt/homebrew/bin/monarch     # only if you linked the monarch command yourself
# Monarch Shot
rm -rf ~/Library/Caches/dev.monarch.Shot ~/Library/Logs/Monarch\ Shot
defaults delete dev.monarch.Shot
# Monarch Displays
rm -rf ~/Library/Logs/Monarch\ Displays
defaults delete dev.monarch.Displays
# The text reader Monarch and Monarch Shot share (once neither is installed)
rm -rf ~/Library/Application\ Support/Monarch\ OCR ~/Library/Caches/dev.monarch.OCR ~/Library/Logs/Monarch\ OCR
```

## Quick start: your first 5 minutes

Once Monarch is running, try these in order:

1. **See every shortcut:** press **⌥ ?** (⌥⇧ /). Leave the sheet open while you learn.
2. **Snap a window:** press **⌥ K**, then press it again to go from ½ to ⅓ to ⅔. **⌥ L** maximizes, and again centers.
3. **Tile what's open:** **⌃⌥⌘ 2** puts your two most recent windows side by side.
4. **Use workspaces:** press **⌥ 2** to switch the screen under the mouse to an empty workspace 2. Then go back with **⌥ 1**, focus a window and press **⌥⇧ 2** to send it to workspace 2. To move every window of an app at once (all your browser windows, say), focus one and press **⌃⇧ 3**. The menu bar shows which workspace each display is on.
5. **Open the overview:** **⌥⌘ Space**, or swipe up with three fingers. Click a window to go to it, or drag it onto another card to move it.
6. **Switch windows:** hold **⌘** and tap **Tab**. A quick ⌘Tab jumps between your last two windows without showing the panel.

> **Modifier key reference:** ⌃ Control · ⌥ Option · ⌘ Command · ⇧ Shift · ↩ Return

> **Coming from another tool?** The [switching guide](docs/guides/switching-to-monarch.md) maps Rectangle, AeroSpace, yabai, Hammerspoon and AltTab shortcuts to Monarch's.

## Keyboard shortcuts

These are the defaults. Every one can be changed in [the config file](#configuration), and **⌥ ?** (⌥⇧ /) always shows the shortcuts you're actually using.

The everyday keys fit under one hand, with the thumb on ⌥:

- **⌥** places the window or goes to a workspace. **⌥⇧** does the same on the other screen, or sends the window.
- **⌃⌥** focuses the window in a direction, and **⌃⌥⇧** swaps with it. **⌥⌘** steps through workspaces.
- The letter keys are laid out like the screen. The right-hand grid is the default; set `keyGrid` to `"left"` for the left-hand one, or `"both"` to have both:

```
right (default)   left
I O P             Q W E        ↖ ↑ ↗
K L ;             A S D   =    ← ▣ →
, . /             Z X C        ↙ ↓ ↘
```

The tables below show the default right-hand keys. With `"left"`, read I→Q, O→W, P→E, K→A, L→S, ;→D, ,→Z, .→X, /→C.

**Pick your own keys** in **Shortcuts…** (menu bar, or the button in Settings): click an action's key and press the new one. Esc cancels, ⌫ removes the key, ↺ restores the default. A key that another action already uses is refused, with that action named. Keys you pick stay as picked whatever `keyGrid` says, so you can keep half the grid on each hand. Monarch's shortcuts pause while a key is being recorded.

**Monarch Shot on its own** has the same recorder: **Keyboard Shortcuts…** in its menu bar menu, for its six screenshot keys (region ⌘⇧ X and text ⌘⇧ 1 by default; window, screen, scroll and pin start with no key). While Monarch runs, Monarch Shot hides and Monarch's own keys are used, so change them in Monarch's **Shortcuts…** then.

macOS binds "Switch to Desktop 1–9" to ⌥ 1–9 on some Macs. Monarch's workspaces replace Spaces, so turn those off in System Settings › Keyboard › Keyboard Shortcuts › Mission Control.

### Snapping and layout

| Shortcut | Action |
|---|---|
| ⌥ K / ; | Left / right half, then ⅓, then ⅔ when pressed again |
| ⌥ O / . | Top / bottom half, then ⅓, then ⅔ when pressed again |
| ⌥ L | Maximize; on a maximized window, center it (70% of the screen) |
| ⌥ I / P / , / / | Top-left / top-right / bottom-left / bottom-right quarter |
| ⌃⌥ F | Center third |
| *(no default)* | `snap.center`, and the explicit thirds `snap.leftThird`, `snap.rightThird`, `snap.leftTwoThirds`, `snap.rightTwoThirds` (⌥ L and the repeat presses above reach them) |
| ⌃⌥⌘ 1…9 | Tile the top N windows on the screen under the mouse |
| ⌃⌥⌘ 0 | Tile all windows on that screen |

### Multiple displays and focus

| Shortcut | Action |
|---|---|
| ⌥⇧ K / ; | Move the window to the display on the left / right |
| ⌥⇧ L | Move the window to the other display and maximize it |
| ⌥ F | Fill the screen without macOS full screen (press again to restore). Always edge to edge, whatever `gaps` says |
| ⌃⌥ = / ⌃⌥ - | Grow / shrink the focused window about its center by 10% of the screen (5% per side). On an axis where one side touches a screen edge, that side stays put. Never past the screen or below 15% of it |
| *(no default)* | `window.nudge.left` `.right` `.up` `.down`: move the focused window 40 pt, always leaving at least 100 pt of it (and its title bar) on the screen |
| ⌃⌥⇧ K / ; / O / . | Swap places with the neighbouring window in that direction (found like directional focus); focus stays on your window. Beeps if there is none |
| ⌥ G | Jump to the other display |
| ⌃⌥ K / ; / O / . | Focus the window to the left / right / above / below |
| ⌃⌥ M | Turn cross-display auto focus on or off (on by default) |
| ⌃⌥ H | Turn same-app hover focus on or off (off by default) |

### Workspaces

| Shortcut | Action |
|---|---|
| ⌥ 1…9, 0 | Show workspace N on the display under the mouse (0 is workspace 10) |
| ⌥⇧ 1…9, 0 | Send the focused window to workspace N |
| ⌃⌥⇧ 1…9, 0 | Send every window on the display under the mouse to workspace N |
| ⌥ Tab | Back to the workspace this display showed before the current one (press again to return) |
| ⌥⌘ Tab / ⌥⌘⇧ Tab | Next / previous workspace, like the four-finger swipe (stops at 1 and 10) |
| *(no default)* | `workspace.moveFollow.1`…`10`: send the focused window to workspace N and switch there with it. Set `followOnSend` to make ⌥⇧ N do this too |
| ⌥ \` | Scratchpad: bring the scratchpad window to this display (centered, focused); press again to hide it |
| ⌥⇧ \` | Make the focused window the scratchpad window (again on it to clear). With `scratchpadApp` set, that app's first window is used until one is marked |
| ⌃⇧ 1…9, 0 | Send every window of the focused app, from any workspace or display, to workspace N on the focused window's display |
| ⌥⇧ [ | Auto-arrange: every app on the screen under the mouse onto a workspace of its kind. Apps with an app rule go to its workspace; the rest are grouped (browsers, code, chat, docs, media, other) onto the workspaces no rule claims, and a group joins a rule of its kind (Terminal goes with a VS Code rule). Minimized, full-screen, scratchpad and ignored windows stay put; pressing it again changes nothing |
| ⌃⌥ P / ⌥⌘ P | Pin the focused window above the others: on its workspace / on every workspace of its screen (again to unpin). While another app is in front a live copy floats in its place (needs Screen Recording); rest the mouse on it or click it to use the real window. Right-click a title bar for the same menu |
| ⌥⇧ R | Bring back all hidden windows |
| ⌥⌘ Space | Open or close the overview (⌥ Space is left free for iTerm's hotkey window) |
| ⌥⇧⌘ Space | Open or close App Exposé for the focused app |

### Terminal

| Shortcut | Action |
|---|---|
| *(no default)* | `app.terminal`: open iTerm, or bring it forward if it's running |
| *(no default)* | `app.terminal.newWindow`: open a new iTerm window |

iTerm's own hotkey usually covers this; bind the actions in `config.jsonc` if you want Monarch to do it. To use another terminal, set `terminalApp` to its bundle id (for example `com.apple.Terminal`).

### Window switcher

| Shortcut | Action |
|---|---|
| ⌘ Tab / ⌘⇧ Tab | Next / previous window, across all workspaces and displays |
| ⌘ W / ⌘ Q (while the switcher is open) | Close the selected window / quit its app (Finder and Monarch itself are skipped). The switcher stays open |
| ⌘ \` / ⌘⇧ \` | Next / previous window in the current workspace only |

While the switcher is open: Tab, ⇧Tab, ← and → move the selection, ↩ or releasing ⌘ picks, ⎋ cancels, and you can hover and click with the mouse.

### App Exposé

⌥⇧⌘ Space, or a three-finger swipe down, shows every window of the focused app on the mouse's display, like macOS's App Exposé: live pictures of the windows, in rows, each keeping its proportions, with its title and where it is ("Workspace 3 (hidden)", "Minimized, from workspace 2") underneath. The cards go by workspace (1, 2, …; the most recent first within one; with several displays, this display's first), then windows with no workspace (scratchpad, off screen), then minimized ones; it starts on the window you used before the current one, like ⌘Tab. Unlike macOS's, it includes windows on hidden workspaces and on other displays, minimized windows and those of a hidden app.

Start typing to search: only windows whose title or place contain every word typed stay (case and accents ignored). ⌫ edits (⌥⌫ a word, ⌘⌫ all; ⌘A selects it, so typing replaces it), ⎋ clears the search (⎋ again closes), and while searching Space types a space instead of opening the window.

The pictures need **Screen Recording** permission. Monarch doesn't ask on its own: until it's allowed, the header says so, and pressing **⌘S** asks macOS and opens the right page of System Settings (reopen Monarch after allowing it). A window that can't be captured (no permission, minimized, its app hidden) shows the app's icon instead. App Exposé opens at once with the last pictures it took (or the app's icon for a window it has no picture of yet) and swaps in fresh ones as they arrive. Pictures are kept only in memory (at most about 150 MB; the least recently shown go first), each until its window closes, and never saved to disk. Turning `appExposePreviews` off drops them. Set `appExposePreviews` to `false` to never capture anything.

Click a card, or select it with the arrows and press ↩, to go to that window: its workspace is shown, or it is un-minimized, and it gets focus. 1–9 opens the card with that number. ⇥ / ⇧⇥ shows the next or previous app. ⌘W closes the selected window and ⌘M minimizes it, and App Exposé stays open. Esc, a right-click, a click outside the cards, or the same key or swipe closes it. To keep macOS's App Exposé on the swipe instead, set `gestures.appExpose` to `"dock"`.

### Overview

Click a window to go to it. Click a card to switch to that workspace. Drag a window onto a card, on any display, to move it there. Start typing to search: the cards and the bottom panel keep only windows whose app, title or workspace (number or name) contain every word typed, and the first match is selected, so ↩ goes there. ⌫ edits (⌥⌫ a word, ⌘⌫ all; ⌘A selects it, so typing replaces it), Esc clears the search (Esc again closes); while searching Space types a space, and digits still switch / send. A card with more windows than fit shows "+N more": scroll over it to see the rest, or press ↓ on its last row (↑ on its first). From the keyboard: arrows select, ⇧ ← / → moves the selected window one card, holding Space while pressing arrows carries it, ⇧ 1–9 / 0 sends it to that workspace (any number, even one without a card), 1–9 and 0 switch, ↩ goes, Esc closes. The × on a window closes it; ⌘W closes the selected window, ⌘M minimizes it and ⌘Q quits its app, and the overview stays open.

Windows on no card are listed in a panel along the bottom: minimized windows (with the workspace they were minimized from), windows of hidden apps, windows on another Space or in full screen, and windows off every screen. Click one, or press ↓ from the bottom row and then ↩, to bring it back. With one selected, hold Space and press ↑ to carry it onto the card above, or press ⇧ 1–9 / 0 to send it to that workspace. Where a minimized window opens is set by `minimizedOpen`.

### Helpers

| Shortcut | Action |
|---|---|
| ⌥ ? (⌥⇧ /) | Show the shortcut sheet |
| ⌃⌥⇧ R | Reload `config.jsonc` |
| ⌃⌥⇧ G | Show gesture status and recent swipes |

### Screenshots

| Shortcut | Action |
|---|---|
| ⌘⇧ X | Capture a region or window: drag to select, or click the highlighted window (Space: windows only, ↩ with nothing selected: the whole screen) |
| ⌘⇧ 1 | Copy the text in a region (or a QR code's contents) |
| menu: Screenshot | Capture a window, the screen, a scrolling capture, or pin a region |

While selecting, a magnifier shows the pixels and color under the cursor. After selecting, drag the handles to resize, arrows nudge (⇧: 10 pt), and the toolbar under the selection has the annotation tools: arrow (A), rectangle (R), highlight (H), ellipse (E), line (L), pen (D), text (I), numbered steps (N), pixelate (X) and blur (B), with colors and sizes; ⌘Z undoes. The actions are single keys too: ↩ or C copies, S saves to `screenshotFolder` (~/Pictures/Screenshots), P pins it above every window, O copies all its text, T lights up its text right on the shot so you can drag over just the part you want and press C (Live Text style; C with nothing selected copies all of it, T or Esc goes back), J starts a scrolling capture, Esc cancels. The ⌘ versions (⌘C, ⌘S, ⌘P, ⌘T, ⌘⇧T) still work. A thumbnail appears in the corner: click it to open the shot, drag it into an app. Settings in config.jsonc: `screenshotFolder`, `screenshotFormat` (`png`, `jpeg` or `heic`), `screenshotThumbnail` (the corner preview, on by default) and `screenshotCopyOnSelect` (copy the moment you let go, without the toolbar).

Pinned shots float above every window: drag to move, scroll to zoom, ⌥-scroll for opacity, double-click or Esc to close, right-click for more. A scrolling capture follows the region while you scroll it (or press Auto-scroll), then Done or ⌘↩ makes one tall picture; Cancel or ⌘. drops it. Scroll too fast and the panel asks you to slow down or back up a little.

It's built for speed: the overlay is ready before you press the key and appears at once, the frozen picture of the screen lands a moment later, and copying puts the image on the clipboard without encoding it until an app pastes. Nothing runs between captures. Needs Screen Recording permission (the Screenshot menu has "Allow Screen Recording…" until it's given).

### Display brightness

The menu bar menu has a brightness slider for every connected display. Each display uses the best way it supports, shown next to its name:

- **Built-in screen and Apple displays:** macOS's own brightness, the same as the brightness keys.
- **DDC:** monitors that answer DDC/CI (checked when they connect) get their real backlight changed, like the buttons on the monitor.
- **software dimming:** every other monitor (DDC turned off in the monitor's menu, or an adapter, dock or HDMI port that doesn't pass DDC through). Monarch darkens the picture through the display's color table. It can only go darker than the monitor's own setting, so set the monitor's own brightness to the most you'll want. It never goes fully black: 0% keeps 15% of the picture. macOS puts the picture back when Monarch quits.

**Auto Brightness (follow the Mac):** macOS adjusts the built-in screen to the room's light (System Settings → Displays → "Automatically adjust brightness"), and with this on every other display follows it. Drag a display's slider while it's on to set how much brighter or darker that display stays; the built-in screen's slider (and the brightness keys) moves them all. It needs the built-in screen with its lid open, or an Apple display. Levels and the auto setting are kept across restarts.

**Touch Bar:** on a MacBook Pro with a Touch Bar, a ☀ button at its right end (the Control Strip, shown whatever app is in front) opens the same sliders and an Auto button; ✕ closes them. `touchBarBrightness: false` removes it. It uses private macOS calls; if a macOS update removes them, only the button goes away.

Don't run MonitorControl (or another dimming app) at the same time: both would change the same screens. The menu warns when it's running.

## Trackpad gestures

| Gesture | Action |
|---|---|
| Four fingers ← / → | Next / previous workspace |
| Three fingers ↑ | Open the overview (it follows your fingers) |
| Three fingers ↓ | App Exposé (swipe again to close). Monarch's own by default; `gestures.appExpose: "dock"` uses macOS's |

**Turn off the matching macOS gestures first.** macOS uses the same swipes for Spaces and Mission Control. If both are on, both will act. Monarch lists any conflicts under **Gestures** in its menu, with a button that opens Trackpad Settings. In **System Settings → Trackpad → More Gestures**, turn off or change *Swipe between full-screen applications*, *Mission Control* and *App Exposé*.

### Resting thumb and palm rejection

A thumb resting on the trackpad is ignored during three- and four-finger swipes, so a resting thumb won't turn a two-finger scroll into a three-finger swipe. Tell Monarch where your thumb rests in the `gestures` section:

```jsonc
"gestures": {
  "thumbArea": "left",
  "thumbAreaWidth": 0.33
}
```

- `thumbArea`: `left` (right-handed, the default), `right` (left-handed), `both` or `anywhere`.
- `thumbAreaWidth`: the width of the area at each side, from 0.1 to 0.5 of the trackpad.
- `thumbCorners`: a contact that lands in one of these corners always counts as a thumb or palm, even if it moves with the fingers. The default is both left corners and the bottom-right one (mirrored for `right`, all four for `both` and `anywhere`). Choose your own with `["topLeft", "bottomLeft", "bottomRight"]` (`topRight` is also allowed).
- `thumbCorner`: the size of each corner (default 0.15 of the width and height; 0 turns corners off).
- `"thumbRejection": false` counts every contact as a finger.

While a three- or four-finger swipe is under way, Monarch also stops it from scrolling the window under the mouse. Without this, the last two fingers to lift, or a thumb plus one finger left on the trackpad, would scroll. Set `"blockScroll": false` to turn this off.

## Configuration

All settings are in one file:

```
~/Library/Application Support/Monarch/config.jsonc
```

It's JSON with comments (JSONC), and Monarch writes it with **every setting already in it**: the settings you use are normal entries, every other one is there commented out (`//`) with its default, and a comment above each says what it accepts. To change one, remove the `//` and edit the value (and make sure the entry before it ends with a comma). `"bindings"` lists every action with its default key the same way. Monarch reads it as JSON5, so trailing commas, `/* */` comments, unquoted keys and single quotes are fine too. VS Code highlights and checks `.jsonc` files out of the box.

Open it from the menu bar (**Open Configuration File**; it opens in TextEdit if no app is set for `.jsonc` files). After editing, press **⌃⌥⇧ R** or choose **Reload Configuration**. Monarch checks the file first: if it finds a mistake (a typo, an unknown action, two actions on the same key, a value out of range), it keeps your current settings and lists the problems in the menu. You can also check the file from a terminal:

```sh
/Applications/Monarch.app/Contents/MacOS/Monarch --check-config
```

Any setting that's missing or commented keeps its default. When Monarch writes the file (Settings, Shortcuts, menu toggles) it changes only the entries it sets: your comments, layout and anything else stay as they are. The previous version is kept as `config.jsonc.bak`, and a symlinked `config.jsonc` (dotfiles) stays a symlink.

### Example: change and turn off shortcuts

```jsonc
"bindings": {
  "snap.maximize": "ctrl+alt+m",
  "focus.toggleCrossScreen": "ctrl+alt+shift+m",
  "switcher.next": ""          // ⌘Tab back to macOS
}
```

The **Shortcuts…** window records keys for you.

An empty string turns a shortcut off. Above, `""` gives ⌘Tab back to macOS. Shortcuts are written as modifiers and a key joined by `+`. The modifiers are `ctrl`, `alt`, `cmd` and `shift`, plus `hyper` (all four) and `meh` (`ctrl+alt+shift`). The modifiers can also be written `control`, `option`/`opt`, `command` or as symbols. Keys are letters, digits, punctuation (`/` `` ` `` `-` `=` `[` `]` `;` `'` `,` `.` `\`), `left` `right` `up` `down`, `return`, `space`, `tab`, `escape`, `delete`, `home`, `end`, `pageup`, `pagedown` and `f1`…`f12`.

### All settings

| Key | Default | Meaning |
|---|---|---|
| `snappingEnabled` | `true` | Master switch for all window shortcuts |
| `crossScreenFocus` | `true` | Moving the mouse to another display focuses the window last used there |
| `sameAppHover` | `false` | Hovering over a window of the focused app focuses it |
| `axTimeout` | `0.25` | Seconds to wait for an app before giving up (0.05–5) |
| `terminalApp` | `"com.googlecode.iterm2"` | Bundle id of the app `app.terminal` opens |
| `keyGrid` | `"right"` | Which letter grid places windows: `"right"` (I O P / K L ; / , . /), `"left"` (Q W E / A S D / Z X C), or `"both"` (the left keys work too, unless something else already uses them) |
| `fullScreen` | `"native"` | `"fill"`: when a window enters macOS full screen (green button, ⌃⌘ F, a video's full-screen button), Monarch takes it back out and fills its display instead, like ⌥ F. It stays on its workspace, in ⌘ Tab and the overview, and the other display stays usable. ⌥ F gives the old size back. Note that a browser video's full screen ends too: the video plays in a window that fills the screen |
| `followOnSend` | `false` | ⌥⇧ N also switches the display to workspace N, with the window focused |
| `minimizedOpen` | `"current"` | Where a minimized window opens when you pick it in the overview's bottom panel (click, or ↓ into the panel then ↩): `"current"` = on the workspace showing on the mouse's display, `"origin"` = on the workspace it was minimized from (that workspace is shown). Also in Settings |
| `workspaceNames` | `{}` | Short names for workspaces, e.g. `{"1": "web", "2": "code"}`. Keys 1–10, 1–12 characters each. Shown in the menu bar (active workspace only, like `[1 web] 3`), under the workspace HUD, and on overview cards |
| `gaps` | `{"outer": 0, "inner": 0}` | Points (0–100) around snapped and tiled windows: `outer` at the screen edge (below the menu bar, beside the Dock), `inner` exactly between two windows. Applies to snapping (every layout), ⌃⌥⌘ N tiling and centering (outer only); maximize gets the outer gap only, ⌥ F ignores it |
| `dragToSnap` | `false` | Drag a window by its title bar to a screen edge or corner to snap it: left or right edge = half, top edge = maximize, corners = quarters. A preview shows where it will go; let go to snap, move away and let go to cancel. Edges between two displays don't count, nor the bottom edge alone |
| `appRules` | `[]` | Per-app rules, see below |
| `scratchpadApp` | `""` | Bundle id of the app the scratchpad uses while no window is marked (launched if it isn't running) |
| `appShortcuts` | `{}` | Shortcut → bundle id of an app to open or bring forward, e.g. `{"hyper+c": "com.apple.calculator"}`. A key an action already uses is reported and skipped. Find an app's bundle id with `osascript -e 'id of app "Calculator"'` |
| `bindings` | see above | Action → shortcut |
| `gestures.enabled` | `true` | Trackpad gestures on or off |
| `appExposePreviews` | `true` | Live window pictures in App Exposé (needs Screen Recording). `false`: app icons only, nothing is captured |
| `gestures.appExpose` | `"monarch"` | What three fingers ↓ opens: `"monarch"` = Monarch's App Exposé (every window of the app, on every workspace), `"dock"` = macOS's App Exposé |
| `gestures.trigger` | `"swipe"` | Four-finger switch fires during the swipe (`swipe`) or when your fingers lift (`lift`) |
| `gestures.threeFinger` / `fourFinger` | `0.07` / `0.10` | How far a swipe must travel to count, as a fraction of the trackpad |
| `gestures.overviewTravel` | `0.18` | Three-finger travel that fully opens the overview |
| `gestures.ratio` | `1.5` | How much more the main direction must move than the other one |
| `gestures.blockScroll` | `true` | Block scrolling during swipes |

### Action names for `bindings`

`snap.left` `snap.right` `snap.top` `snap.bottom` `snap.maximize` `snap.center` `snap.topLeft` `snap.topRight` `snap.bottomLeft` `snap.bottomRight` `snap.leftThird` `snap.centerThird` `snap.rightThird` `snap.leftTwoThirds` `snap.rightTwoThirds` · `screen.moveWest` `screen.moveEast` `screen.moveNextMaximize` `window.fillToggle` · `focus.toggleCrossScreen` `focus.toggleSameAppHover` `focus.otherScreen` `focus.west` `focus.east` `focus.north` `focus.south` · `arrange.all` `arrange.1`…`arrange.9` · `switcher.next` `switcher.previous` `switcher.workspaceNext` `switcher.workspacePrevious` · `workspace.1`…`workspace.10` `workspace.move.1`…`workspace.move.10` `workspace.sendAll.1`…`workspace.sendAll.10` `workspace.gatherApp.1`…`workspace.gatherApp.10` `workspace.moveFollow.1`…`workspace.moveFollow.10` `workspace.backAndForth` `workspace.next` `workspace.previous` `workspace.restoreAll` `workspace.restoreAll.alt` `workspace.autoArrange` `workspace.pin` `workspace.pinGlobal` · `window.grow` `window.shrink` `window.nudge.left` `window.nudge.right` `window.nudge.up` `window.nudge.down` `window.swap.west` `window.swap.east` `window.swap.north` `window.swap.south` · `scratchpad.toggle` `scratchpad.set` · `overview.toggle` `appExpose.toggle` · `help.show` `config.reload` `gestures.status`

### Settings window

**Settings…** in the menu (⌘, while the menu is open) opens a small window with the common settings: cross-screen focus, same-app hover, follow on send, drag to snap, gaps, launch at login and the terminal app. It also has **Edit Shortcuts…**, **Edit config.jsonc…** and **Reload** buttons, and shows how many app rules and workspace names you have (those are edited in the file). Changes are written into `config.jsonc` (only the keys you changed) and applied at once. If `config.jsonc` can't be read or has an error, the window says so and writes nothing. It shows the file's current values each time it opens.

### Command line

Monarch's own binary doubles as a command for the running app, so you can drive it from a terminal, Raycast, Alfred, Shortcuts or a script:

```sh
monarch workspace.3            # any action name, as if you pressed its shortcut
monarch snap.left
monarch scratchpad.toggle
monarch list                   # every action name
monarch status                 # workspaces per display, as JSON
monarch reload                 # re-read config.jsonc
monarch --help
```

Exit codes: 0 done, 1 unknown action or error, 2 Monarch isn't running. Actions that act on "the screen under the mouse" or "the focused window" act on whatever that is when the command runs, so from a launcher that is the screen and window you were on.

With Homebrew the cask puts `monarch` on your PATH. With a manual install, link it once:

```sh
sudo ln -s /Applications/Monarch.app/Contents/MacOS/Monarch /usr/local/bin/monarch
```

(Use `/opt/homebrew/bin` on Apple silicon if `/usr/local/bin` doesn't exist.) The name must be `monarch` in lower case. The command talks to the app over a private socket in `~/Library/Application Support/Monarch/` (folder `700`, socket `600`; other users are refused) and never starts a second copy of Monarch. It runs any action except the ⌘Tab switcher (it needs ⌘ held) and `screenshot.screen` (a program shouldn't get a picture of your screen through Monarch's Screen Recording permission without you choosing it; the other screenshot modes wait for you to select something).

- **Raycast:** a Script Command with the body `/usr/local/bin/monarch workspace.3` (mode `silent`), or Quicklinks calling a shell script.
- **Alfred:** a Run Script workflow action (`/bin/zsh`) with `/usr/local/bin/monarch scratchpad.toggle`.
- **Shortcuts:** the **Run Shell Script** action with `/usr/local/bin/monarch snap.maximize`.

### App rules

`appRules` is a list. Each rule names an app by bundle id and says where its **new** windows go, or that Monarch leaves it alone:

```jsonc
"appRules": [
  { "app": "com.tinyspeck.slackmacgap", "workspace": 3, "display": "external" },
  { "app": "com.apple.Music", "workspace": 9 },
  { "app": "com.apple.calculator", "ignore": true }
]
```

| Field | Meaning |
|---|---|
| `app` | Bundle id (required, case-insensitive) |
| `workspace` | 1–10. Without it, the workspace showing on the target display |
| `display` | `main` (the one with the menu bar), `builtin`, `external`, `left`, `right`, a number counted from the left (`1`, `2`), or part of the display's name. An unknown display leaves the window where it opened |
| `ignore` | `true`: Monarch never moves the app's windows (wins over the other fields) |

- Assign rules apply to windows that open after Monarch has started (including the first window of an app you launch later), not to windows already open when Monarch starts. A window counts as new only when its app announced its creation after Monarch was already watching the app (or it is the first window of an app launched less than 30 s earlier); a window that existed before and was merely read late is never moved. The window is moved without switching what you see; if its workspace is showing on that display it is just moved there. Windows Monarch itself brings back from a hidden workspace never trigger a rule.
- Auto-arrange (⌥⇧ [) also uses each rule's `workspace`, for windows already open on the screen under the mouse. A rule pinned to another display is left out.
- An ignored app's windows stay on screen on every workspace: a workspace switch doesn't park them, and send-all, gather, auto-arrange, ⌥⇧ N, tiling (⌃⌥⌘ N) and dragging in the overview skip them. Snapping the focused window by hand still works, and the switcher and overview still list them.
- Only the first rule for an app is used. A rule with an empty app, a workspace outside 1–10 or nothing to do is reported in the menu and dropped.

### Scratchpad

Press ⌥⇧ \` on a window to make it the scratchpad window. ⌥ \` then brings it to the display under the mouse, centered at its own size, on the current workspace. Press it again to hide it; a hidden scratchpad window belongs to no workspace, so no workspace switch shows it (⌥⇧ R and quitting still bring it back). If it is showing but not focused, the key focuses it. The mark survives restarts and clears when the window closes.

## How workspaces work

Monarch doesn't use macOS Spaces. A window on a hidden workspace is moved just off a corner of its own display, and its exact position is saved. When you switch back, it returns to the same place. As a result:

- Switching is instant, with no animation, and each display switches on its own.
- Workspaces are saved in `~/Library/Application Support/Monarch/workspaces.json` and survive restarts.
- When a display is unplugged (and stays gone for 2 s), its windows, including the ones on its hidden workspaces, are brought onto the remaining display so none get lost. The other displays keep their workspace and parked windows. Monarch remembers the unplugged display's workspace and where each window lived. Plug the same display back in, without restarting your Mac, and its workspaces return: windows that were showing go back to their place, the ones on hidden workspaces are parked again, and a hidden scratchpad window stays hidden. Windows you closed meanwhile are dropped, and a window you sent to another workspace in the meantime stays there. Monarch learns where windows are while the displays are steady, because macOS moves a display's windows around the moment it is unplugged. Minimized windows and windows of hidden apps are not remembered.
- Changing a display's resolution or rearranging displays forgets nothing; parked windows are parked again at the new geometry. A monitor that blinks off and on changes nothing. ⌥⇧ R brings every window back and also forgets unplugged displays.
- **If you quit Monarch, press ⌥⇧ R first** to bring back all hidden windows. Otherwise they stay just off-screen until Monarch runs again.

## Troubleshooting

**Shortcuts do nothing.** Check that Monarch is allowed under **Privacy & Security → Accessibility**. The menu shows "Accessibility: allowed" when it is. If you replaced the app with a new copy, remove Monarch from that list and add it again.

**Some shortcuts don't work.** Another app may have taken them first. The menu shows "Shortcuts: N active, M taken by another app" and lists which ones. Rebind them in `config.jsonc`.

**My config changes don't apply.** Look for `Config:` lines in the menu, or run `Monarch --check-config`. A file with a mistake is never applied, and it's never overwritten.

**Gestures fire twice, or macOS switches Spaces too.** Turn off the matching macOS trackpad gestures (see [Trackpad gestures](#trackpad-gestures)). Press ⌃⌥⇧ G to see what Monarch detected.

**A two-finger scroll opens the overview.** A resting thumb is being counted as a finger. Set `thumbArea` to match the hand you use, or make `thumbAreaWidth` larger.

**Windows disappeared.** Press ⌥⇧ R to bring back every hidden window.

**It doesn't start at login.** Run `Monarch --login-status`, then `Monarch --register-login`, and allow it under **System Settings → General → Login Items**.

**A monitor's brightness slider only darkens it, or says "software dimming".** The monitor didn't answer DDC. Turn on DDC/CI in the monitor's own menu, or connect it with USB-C / DisplayPort directly instead of through an adapter or dock, then plug it in again. Monarch asks again when it connects.

**Something feels slow.** The **Performance** submenu shows how long each action took. **Copy Report** copies it for a bug report.

## FAQ

**How is Monarch different from Rectangle or Magnet?**
Those snap windows. Monarch snaps windows too, and also adds workspaces, an overview, a window switcher, auto focus and trackpad gestures in one small app.

**How is it different from yabai, Amethyst or AeroSpace?**
Monarch doesn't tile automatically. Windows stay where you put them until you snap or tile them. Like AeroSpace, it has its own workspaces instead of macOS Spaces, and it never asks you to turn off System Integrity Protection.

**Do I need Hammerspoon?**
No. Monarch replaces a Hammerspoon setup and runs on its own, and doesn't talk to Hammerspoon. The [switching guide](docs/guides/switching-to-monarch.md) maps Hammerspoon window-management setups to Monarch's shortcuts.

**Does it need Screen Recording permission?**
Only for two optional things: App Exposé's live window previews, and the floating copy that keeps a pinned window on top. Without it (or with `appExposePreviews` set to `false`) App Exposé shows app icons instead, and a pinned window isn't kept above other apps. The overview and switcher show window titles and app icons, never screenshots.

**Does it work with one display?**
Yes. Features for multiple displays simply have nothing to do.

**Is it free?**
Yes. It's open source under the MIT License.

## Build from source

Requires macOS 15+ and the Swift 6 toolchain (the Command Line Tools are enough; Xcode isn't needed).

```sh
git clone https://github.com/pankaj1980patel/monarch.git
cd monarch
swift run MonarchChecks        # run the logic checks
scripts/build-app.sh --run     # build, sign, install to ~/Applications and launch
scripts/build-app.sh --app shot --run       # Monarch Shot instead (or --app displays)
scripts/build-app.sh --all --run            # all three
```

The build script signs each build with a local self-signed identity, so you don't have to grant Accessibility again after every rebuild.

To make a release zip, run `scripts/build-app.sh --release` (with `--app` or `--all` for the others). It builds a universal binary (Apple silicon + Intel) and writes `dist/Monarch-<version>.zip` (`MonarchShot-…`, `MonarchDisplays-…`). The app icons are drawn by `swift scripts/make-icons.swift` into `Resources/AppIcons`. With an Apple Developer account, set `MONARCH_DEVELOPER_ID` and `MONARCH_NOTARY_PROFILE` to sign it with your Developer ID and notarize it (see the top of the script).

**Project layout:**
- `Sources/MonarchCore`: pure logic (geometry, layouts, workspaces, gestures, config) with no AppKit, so it can be checked on its own.
- `Sources/MonarchKit`: what every app shares: the log, global shortcuts, the display list, notices, Launch at Login.
- `Sources/OCRKit`: reading text with Vision, the shared helper (`OCRWorker`) and its socket protocol.
- `Sources/ShotKit`: screenshots (capture, annotate, pin, OCR, scrolling capture), with the pure parts in `Model/`.
- `Sources/DisplaysKit`: display brightness (macOS, DDC, software dimming, Auto Brightness, the Touch Bar, the menu sliders).
- `Sources/Monarch`: the window manager app (Accessibility, workspaces, gestures, UI), with one folder per feature in `Features/`. It links ShotKit and DisplaysKit.
- `Sources/MonarchShot`, `Sources/MonarchDisplays`: the two small apps around ShotKit and DisplaysKit.
- `Sources/MonarchOCR`: the Monarch OCR helper app.
- `Tests/MonarchChecks`: checks for the pure logic.

## Logs and issue reports

Monarch logs what it does (launch and quit, config, shortcuts that failed to register, workspace switches and windows that couldn't be moved, display changes, gestures) to `~/Library/Logs/Monarch/monarch.log`. The other apps log to `~/Library/Logs/Monarch Shot/monarch-shot.log`, `~/Library/Logs/Monarch Displays/monarch-displays.log` and `~/Library/Logs/Monarch OCR/monarch-ocr.log`. The file is kept across restarts and rotates at 1 MB. Window titles are never logged. The same lines go to the system log under `dev.monarch.Monarch`:

```sh
log show --last 1h --predicate 'subsystem == "dev.monarch.Monarch"'
```

To report a problem, choose **Save Diagnostics Report…** in the menu. It writes one text file with the version and commit, macOS, displays, permissions, config problems, gesture and workspace state, timings and the recent log, and shows it in Finder.

## Design and architecture

See [docs/blueprint.html](docs/blueprint.html) for the architecture, performance rules and roadmap.

## Contributing

Bug reports and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for how to build, how the code is organized and what to include in a bug report. Changes in each version are listed in [CHANGELOG.md](CHANGELOG.md).

## License

Monarch is released under the [MIT License](LICENSE).

---

*Keywords: macOS window manager, window snapping, tiling window manager for Mac, virtual desktops, workspaces, Spaces alternative, Mission Control alternative, window switcher, alt-tab for windows, focus follows mouse, trackpad gestures, multi-monitor, menu bar app, Swift, Rectangle alternative, yabai alternative, AeroSpace alternative.*
