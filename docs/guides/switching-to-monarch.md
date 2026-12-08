# Switching to Monarch from Rectangle, AeroSpace, yabai or Hammerspoon

This guide maps what you already use to Monarch's shortcuts and settings, so you can switch in a few minutes. Every Monarch shortcut can be changed in `~/Library/Application Support/Monarch/config.jsonc` (see [Configuration](../../README.md#configuration)), so you can also keep your old keys.

**Before you start:** quit the old tool, or at least turn off its shortcuts. Two apps can't use the same key combination, and Monarch lists any shortcut that another app took first in its menu.

## From Rectangle or Magnet

Monarch's default keys are built for one hand: ⌥ plus the letter keys laid out like the screen (I O P / K L ; / , . /, or Q W E / A S D / Z X C with `"keyGrid": "left"`). Rectangle uses ⌃⌥ with arrows and letters.

| Rectangle | Rectangle default | Monarch default |
|---|---|---|
| Left / right half | ⌃⌥ ← / → | ⌥ K / ; (press again for ⅓, then ⅔) |
| Top / bottom half | ⌃⌥ ↑ / ↓ | ⌥ O / . (press again for ⅓, then ⅔) |
| Maximize | ⌃⌥ ↩ | ⌥ L |
| Center | ⌃⌥ C | ⌥ L on a maximized window |
| Top-left / top-right quarter | ⌃⌥ U / I | ⌥ I / P |
| Bottom-left / bottom-right quarter | ⌃⌥ J / K | ⌥ , / / |
| First / center / last third | ⌃⌥ D / F / G | ⌥ K ×2 / ⌃⌥ F / ⌥ ; ×2 |
| First / last two-thirds | ⌃⌥ E / T | ⌥ K ×3 / ⌥ ; ×3 |
| Next / previous display | ⌃⌥⌘ → / ← | ⌥⇧ ; / K |
| Almost maximize | ⌃⌥ ⌫ | not built in; ⌥ F fills the screen |

**To keep Rectangle's keys,** paste these entries into the `"bindings"` section of `config.jsonc`, replacing the commented lines for the same actions (it also moves directional focus back to ⌃⌥⇧ arrows):

```jsonc
"snap.left": "ctrl+alt+left",
"snap.right": "ctrl+alt+right",
"snap.top": "ctrl+alt+up",
"snap.bottom": "ctrl+alt+down",
"snap.maximize": "ctrl+alt+return",
"snap.center": "ctrl+alt+c",
"snap.topLeft": "ctrl+alt+u",
"snap.topRight": "ctrl+alt+i",
"snap.bottomLeft": "ctrl+alt+j",
"snap.bottomRight": "ctrl+alt+k",
"snap.leftThird": "ctrl+alt+d",
"snap.rightThird": "ctrl+alt+g",
"snap.leftTwoThirds": "ctrl+alt+e",
"snap.rightTwoThirds": "ctrl+alt+t",
"screen.moveWest": "ctrl+alt+cmd+left",
"screen.moveEast": "ctrl+alt+cmd+right",
"focus.west": "ctrl+alt+shift+left",
"focus.east": "ctrl+alt+shift+right",
"focus.north": "ctrl+alt+shift+up",
"focus.south": "ctrl+alt+shift+down"
```

**What you get in addition:** ten workspaces per display, an overview, a window switcher, auto focus and trackpad gestures.

**What's different:** drag-to-edge snapping is off until you set `dragToSnap`, and gaps are set with `gaps` in `config.jsonc`.

## From AeroSpace

Both use their own workspaces instead of macOS Spaces and hide windows by moving them off screen, so the model will feel familiar.

| AeroSpace (common setup) | Monarch default |
|---|---|
| ⌥ 1…9: switch workspace | ⌥ 1…9, ⌥ 0 for workspace 10 (the display under the mouse) |
| ⌥⇧ 1…9: move window to workspace | ⌥⇧ 1…9, ⌥⇧ 0 |
| Move all windows of an app (via a script) | ⌃⇧ 1…9, 0 |
| ⌥ H/J/K/L: focus left/down/up/right | ⌃⌥ K / . / O / ; |
| Tiling layout | ⌃⌥⌘ 0 tiles every window on the screen, ⌃⌥⌘ 1…9 the top N |
| `aerospace.toml` | `config.jsonc`, JSON with comments (checked before it's applied) |

**What's different:**
- Monarch doesn't tile automatically. Windows stay where you put them until you snap or tile them.
- Workspaces belong to a display: each display has its own ten, and ⌥ N switches the one under the mouse.
- Monarch adds an overview of all workspaces, a ⌘Tab window switcher and trackpad gestures.

To use vim-style focus keys, rebind them (⌥ K and ⌥ L already snap, so this uses `hyper`, all four modifiers):

```jsonc
"bindings": {
  "focus.west": "hyper+h",
  "focus.south": "hyper+j",
  "focus.north": "hyper+k",
  "focus.east": "hyper+l"
}
```

## From yabai and skhd

| yabai / skhd idea | Monarch |
|---|---|
| Spaces created and managed by yabai | Monarch's own workspaces, no Spaces needed, SIP stays on |
| `yabai -m window --focus west` | ⌃⌥ K (`focus.west`) |
| `yabai -m window --space 2` | ⌥⇧ 2 (`workspace.move.2`) |
| `yabai -m window --display next` | ⌥⇧ ; (`screen.moveEast`) |
| focus follows mouse | `crossScreenFocus` (between displays), `sameAppHover` (within one app) |
| skhd hotkey file | `bindings` in `config.jsonc` |

**What's different:** no automatic BSP tiling and no scripting interface. Monarch doesn't need System Integrity Protection turned off for any feature.

## From Hammerspoon

Monarch was written to replace a Hammerspoon window setup.

- Monarch doesn't read anything from Hammerspoon: set up your workspaces, gestures and keys in Monarch (Settings, Shortcuts, or `config.jsonc`).
- Remove the window parts of your `init.lua` (shortcuts, workspaces, gestures) so the two don't fight over the same keys and windows.
- Things Hammerspoon can do that Monarch doesn't: anything scripted in Lua. Keep Hammerspoon for those, with the window shortcuts removed.

## From AltTab or the macOS ⌘Tab

Monarch's ⌘Tab lists **windows**, not apps, most recently used first, across every workspace and display. It raises only the window you pick. ⌘\` does the same for the current workspace only.

To keep the macOS app switcher, turn Monarch's off:

```jsonc
"bindings": {
  "switcher.next": "",
  "switcher.previous": ""
}
```

## From BetterTouchTool or Swish (gestures)

| Gesture | Monarch |
|---|---|
| Four fingers ← / → | Next / previous workspace |
| Three fingers ↑ | Overview |
| Three fingers ↓ | App Exposé (Monarch's own, every workspace; ⌥⇧⌘ Space too) |

Turn off the matching gestures in **System Settings → Trackpad → More Gestures** and in the other app, or both will act. Monarch lists conflicts it detects under **Gestures** in its menu.
