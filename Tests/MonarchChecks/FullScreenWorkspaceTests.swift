import Foundation
import MonarchCore

/// Windows in macOS full screen stay owned by their workspace (see `WorkspaceState.fullScreen`).
struct FullScreenWorkspaceTests {
    func testOwnershipIsKeptAndForgotten() {
        var s = WorkspaceState()
        s.activate(2, on: "A")
        expect(s.noteFullScreen(7, scr: "A", ws: 2))
        expect(!s.noteFullScreen(7, scr: "A", ws: 3))                       // first owner kept
        expect(s.fullScreenOwner(7) == FullScreenWindow(ws: 2, scr: "A"))
        expect(s.workspace(of: 7, displayUUID: "A") == (2, true))           // its workspace shows
        s.activate(4, on: "A")
        expect(s.workspace(of: 7, displayUUID: "A") == (2, false))          // still workspace 2, now hidden
        expect(s.used(on: "A") == [2, 4])                                    // keeps workspace 2 in the menu bar
        expect(s.fullScreenWindows(of: 2, on: "A") == [7] && s.fullScreenWindows(of: 2, on: "B").isEmpty)
        expect(!s.isParked(7))                                               // never parked
        expect(s.forgetFullScreen(7) == FullScreenWindow(ws: 2, scr: "A"))
        expect(s.fullScreen == nil && s.forgetFullScreen(7) == nil)
    }

    func testSavedAndOlderFilesLoad() throws {
        var s = WorkspaceState()
        s.noteFullScreen(9, scr: "A", ws: 3)
        let back = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(s))
        expect(back.fullScreenOwner(9) == FullScreenWindow(ws: 3, scr: "A"))
        let old = try JSONDecoder().decode(WorkspaceState.self, from: Data(#"{"active":{"A":2},"hidden":{}}"#.utf8))
        expect(old.fullScreen == nil && old.activeWorkspace("A") == 2)
        // Window ids start again at every boot: another boot's entries mean other windows.
        var b = back
        b.boot = "one"
        b.adopt(boot: "two")
        expect(b.fullScreen == nil)
    }

    func testArrival() {
        // Asked for: always that window.
        expect(WorkspaceArrival.window(asked: 5, restored: [1, 2], fullScreen: [9], mru: [9]) == 5)
        // The full-screen window was used after the top window: its Space is shown.
        expect(WorkspaceArrival.window(asked: nil, restored: [1, 2], fullScreen: [9], mru: [9, 2]) == 9)
        // The top window was used last: the desktop as before.
        expect(WorkspaceArrival.window(asked: nil, restored: [1, 2], fullScreen: [9], mru: [2, 9]) == 2)
        // A window below the top doesn't outrank it (the top window is what shows).
        expect(WorkspaceArrival.window(asked: nil, restored: [1, 2], fullScreen: [], mru: [1]) == 2)
        // Nothing known: the top window, else a full-screen one, else nothing.
        expect(WorkspaceArrival.window(asked: nil, restored: [1, 2], fullScreen: [9], mru: []) == 2)
        expect(WorkspaceArrival.window(asked: nil, restored: [], fullScreen: [9], mru: []) == 9)
        expect(WorkspaceArrival.window(asked: nil, restored: [], fullScreen: [], mru: [3]) == nil)
    }

    func testOverviewCardsListFullScreenWindowsUnderTheirWorkspace() {
        let c = OverviewModel.cards(active: 1, visible: [10], parked: [(20, 2, 1)], fullScreen: [(31, 1), (30, 3), (32, 2)])
        expect(c.map(\.workspace) == [1, 2, 3, 4] && c.last?.isPlus == true)
        expect(c[0].windows == [10, 31])                                     // after the desktop's windows
        expect(c[1].windows == [20, 32])
        expect(c[2].windows == [30])                                         // a workspace with only a full-screen window
    }
}

/// The switcher shows VS Code's folder first and the rest of the title under it.
struct WindowTitleTests {
    func testEditorTitles() {
        let code = "com.microsoft.VSCode", cursor = "com.todesktop.230313mzl4w4u92"
        expect(WindowLabel.lines("config.jsonc — monarch", bundleID: code) == ("monarch", "config.jsonc"))
        expect(WindowLabel.lines("● main.swift — monarch", bundleID: code) == ("monarch", "● main.swift"))
        expect(WindowLabel.lines("monarch", bundleID: code) == ("monarch", nil))                 // no file open
        expect(WindowLabel.lines("a.ts — api — Visual Studio Code", bundleID: code) == ("api", "a.ts"))
        expect(WindowLabel.lines("diff — a.ts ↔ b.ts — api", bundleID: code) == ("api", "diff — a.ts ↔ b.ts"))
        expect(WindowLabel.lines("", bundleID: code) == ("", nil))
        // Cursor: the same list as the overview's.
        expect(WindowLabel.lines("a.ts — api", bundleID: cursor) == ("api", "a.ts"))
        // A project folder named like the app is still the folder…
        expect(WindowLabel.lines("main.swift — Code", bundleID: code) == ("Code", "main.swift"))
        expect(WindowLabel.lines("main.swift — Cursor", bundleID: cursor) == ("Cursor", "main.swift"))
        // …but "file — folder — Code" ends with the app's name.
        expect(WindowLabel.lines("main.swift — api — Code", bundleID: code) == ("api", "main.swift"))
        expect(WindowLabel.label(appName: "Code", bundleID: code, title: "main.swift — Code") == ("Code", "main.swift"))
        // Other apps: the title as it is.
        expect(WindowLabel.lines("Inbox — Mail", bundleID: "com.apple.mail") == ("Inbox — Mail", nil))
        expect(WindowLabel.lines("x — y", bundleID: nil) == ("x — y", nil))
    }
}

/// Holding a key repeats only the actions where that makes sense.
struct KeyRepeatTests {
    func testWhichActionsRepeat() {
        for a: Action in [.switcherNext, .nudgeLeft, .windowGrow, .windowShrink, .focusWest, .focusSouth] { expect(a.repeatsWhenHeld) }
        // Holding ⌥ Tab flipped between two workspaces many times a second.
        for a: Action in [.workspaceBackAndForth, .workspace2, .workspaceNext, .toggleOverview, .scratchpadToggle, .snapLeft, .maximize] {
            expect(!a.repeatsWhenHeld)
        }
    }
}
