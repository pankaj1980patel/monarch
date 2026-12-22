import CoreGraphics
import Foundation
import MonarchCore

struct ShortcutTests {
    func parsesModifiersAndKeys() throws {
        let s = try require(Shortcut("ctrl+alt+cmd+left"))
        expect(s.keyCode == 123)
        expect(s.modifiers == Shortcut.control | Shortcut.option | Shortcut.cmd)
        expect(s.description == "⌃⌥⌘ ←")
        expect(Shortcut("ctrl+alt+delete")?.keyCode == 51)
        expect(Shortcut("ctrl+cmd+f")?.keyCode == 3)
    }

    static let unbound: [Action] = [.center, .leftThird, .rightThird, .leftTwoThirds, .rightTwoThirds,
                                    .restoreAllWindowsAlt, .openTerminal, .newTerminalWindow,
                                    .switcherWorkspaceNext, .switcherWorkspacePrevious,
                                    // Screenshots: only region (⌘⇧ X) and text (⌘⇧ 1) have a key; the rest are in the menu.
                                    .screenshotWindow, .screenshotScreen, .screenshotScroll, .screenshotPin]

    func rejectsBadInput() {
        expect(Shortcut("ctrl+alt") == nil)
        expect(Shortcut("ctrl+a+b") == nil)
        expect(Shortcut("ctrl+nosuchkey") == nil)
    }

    func everyDefaultParsesAndIsUnique() {
        let parsed = Action.allCases.compactMap { Shortcut($0.defaultShortcut) }
        // No default key: moveFollow, nudge, center and the explicit thirds (⌥ S and the ⌥ W/A/D/X
        // cycles reach them), the second restore key, the terminal (iTerm has its own hotkey), and the
        // this-workspace switcher (⌘` stays macOS's).
        expect(Set(Action.allCases.filter { $0.defaultShortcut.isEmpty })
               == Set(Self.unbound + Action.allCases.filter { $0.moveFollowWorkspace != nil || $0.nudgeDirection != nil }))
        expect(parsed.count == Action.allCases.count - 28)
        expect(Set(parsed).count == parsed.count)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension ShortcutTests: Suite {
    static var tests: [Test<ShortcutTests>] { [
        ("parsesModifiersAndKeys", ShortcutTests.parsesModifiersAndKeys),
        ("rejectsBadInput", ShortcutTests.rejectsBadInput),
        ("everyDefaultParsesAndIsUnique", ShortcutTests.everyDefaultParsesAndIsUnique),
    ] }
}

struct ShortcutRegressionTests {
    func testDescriptionSymbolsForSpecialKeys() {
        var ok = true
        func soft(_ c: @autoclosure () -> Bool, line: Int = #line) { if !c() { ok = false; print("  soft check failed at line \(line)") } }
        let pairs: [(String, String)] = [("left", "←"), ("right", "→"), ("up", "↑"), ("down", "↓"), ("return", "↩"),
                                         ("delete", "⌫"), ("space", "Space"), ("tab", "⇥"), ("escape", "⎋"),
                                         ("enter", "↩"), ("backspace", "⌫"), ("esc", "⎋")]
        for (k, sym) in pairs {
            soft(Shortcut("ctrl+" + k)?.description == "⌃ " + sym)
        }
        soft(Shortcut("a")?.description == " A")
        soft(Shortcut("cmd+`")?.description == "⌘ `")
        soft(Shortcut("alt+/")?.description == "⌥ /")
        soft(Shortcut("alt+5")?.description == "⌥ 5")
        soft(Shortcut("ctrl+f12")?.description == "⌃ F12")
        soft(Shortcut("ctrl+home")?.description == "⌃ HOME")
        expect(ok)
    }

    func testModifierOrderIsFixed() {
        expect(Shortcut("cmd+shift+alt+ctrl+a")?.description == "⌃⌥⇧⌘ A")
        expect(Shortcut("ctrl+alt+shift+cmd+a")?.description == "⌃⌥⇧⌘ A")
        expect(Shortcut("shift+cmd+a")?.description == "⇧⌘ A")
        expect(Shortcut("alt+ctrl+a")?.description == "⌃⌥ A")
        expect(Shortcut("cmd+tab")?.description == "⌘ ⇥")
        expect(Shortcut("ctrl+alt+shift+cmd+a")?.modifiers == Shortcut.control | Shortcut.option | Shortcut.shift | Shortcut.cmd)
        expect(Shortcut.cmd == 256 && Shortcut.shift == 512 && Shortcut.option == 2048 && Shortcut.control == 4096)
    }

    func testAliasesCaseAndWhitespace() {
        var ok = true
        func soft(_ c: @autoclosure () -> Bool, line: Int = #line) { if !c() { ok = false; print("  soft check failed at line \(line)") } }
        for text in ["cmd+a", "command+a", "⌘+a", "CMD+A", "Command+a", " cmd + a "] {
            soft(Shortcut(text)?.modifiers == Shortcut.cmd && Shortcut(text)?.keyCode == 0)
        }
        for text in ["alt+a", "opt+a", "option+a", "⌥+a", "ALT+a"] { soft(Shortcut(text)?.modifiers == Shortcut.option) }
        for text in ["ctrl+a", "control+a", "⌃+a", "Ctrl+A"] { soft(Shortcut(text)?.modifiers == Shortcut.control) }
        for text in ["shift+a", "⇧+a", "SHIFT+a"] { soft(Shortcut(text)?.modifiers == Shortcut.shift) }
        soft(Shortcut("CTRL+Alt+LEFT")?.keyCode == 123)
        soft(Shortcut("ctrl+a") == Shortcut("CONTROL+A"))
        soft(Shortcut("ctrl+a") != Shortcut("ctrl+b"))
        soft(Shortcut("ctrl+a") != Shortcut("alt+a"))
        soft(Set([Shortcut("ctrl+a")!, Shortcut("control+a")!]).count == 1)
        // Duplicate modifiers collapse.
        soft(Shortcut("ctrl+ctrl+a")?.modifiers == Shortcut.control)
        // No modifier is allowed.
        soft(Shortcut("f5")?.modifiers == 0 && Shortcut("f5")?.keyCode == 96)
        expect(ok)
    }

    func testKeyCodeAliasesAndSpotChecks() {
        var ok = true
        func soft(_ c: @autoclosure () -> Bool, line: Int = #line) { if !c() { ok = false; print("  soft check failed at line \(line)") } }
        soft(Shortcut("return")?.keyCode == 36 && Shortcut("enter")?.keyCode == 36)
        soft(Shortcut("escape")?.keyCode == 53 && Shortcut("esc")?.keyCode == 53)
        soft(Shortcut("delete")?.keyCode == 51 && Shortcut("backspace")?.keyCode == 51)
        soft(Shortcut("forwarddelete")?.keyCode == 117)
        let spots: [(String, UInt32)] = [("a", 0), ("s", 1), ("z", 6), ("p", 35), ("`", 50), ("/", 44), ("0", 29), ("1", 18),
                                         ("9", 25), ("tab", 48), ("space", 49), ("left", 123), ("right", 124), ("down", 125),
                                         ("up", 126), ("f1", 122), ("f12", 111), ("home", 115), ("end", 119),
                                         ("pageup", 116), ("pagedown", 121), ("=", 24), ("-", 27), (";", 41), (",", 43), (".", 47)]
        for (k, c) in spots { soft(Shortcut(k)?.keyCode == c) }
        expect(ok)
    }

    func testRejects() {
        expect(Shortcut("") == nil)
        expect(Shortcut("+") == nil)
        expect(Shortcut("ctrl") == nil)
        expect(Shortcut("ctrl+alt+cmd+shift") == nil)
        expect(Shortcut("ctrl+nosuchkey") == nil)
        expect(Shortcut("a+b") == nil)
        expect(Shortcut("ctrl+a+left") == nil)
        expect(Shortcut("f13") == nil)
        expect(Shortcut("meta+a") == nil)
        expect(Shortcut("super+a") == nil)
        expect(Shortcut("ctrl+ä") == nil)
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension ShortcutRegressionTests: Suite {
    static var tests: [Test<ShortcutRegressionTests>] { [
        ("testDescriptionSymbolsForSpecialKeys", ShortcutRegressionTests.testDescriptionSymbolsForSpecialKeys),
        ("testModifierOrderIsFixed", ShortcutRegressionTests.testModifierOrderIsFixed),
        ("testAliasesCaseAndWhitespace", ShortcutRegressionTests.testAliasesCaseAndWhitespace),
        ("testKeyCodeAliasesAndSpotChecks", ShortcutRegressionTests.testKeyCodeAliasesAndSpotChecks),
        ("testRejects", ShortcutRegressionTests.testRejects),
    ] }
}

/// Only the macOS shortcuts Monarch registered itself are turned off.
struct SystemShortcutTests {
    func testOnlyOwnedShortcutsAreTurnedOff() {
        let cmdTab = Shortcut("cmd+tab")!, cmdShiftTab = Shortcut("cmd+shift+tab")!, other = Shortcut("ctrl+alt+left")!
        expect(SystemShortcuts.owned(by: [cmdTab, other]) == [1])
        expect(SystemShortcuts.owned(by: [cmdTab, cmdShiftTab, Shortcut("cmd+`")!]) == [1, 2, 6])
        expect(SystemShortcuts.owned(by: [other]).isEmpty)
        expect(SystemShortcuts.owned(by: []).isEmpty)
    }

    /// ⌘Tab and ⌘⇧Tab are Monarch's by default; ⌘` stays macOS's (next window of the same app).
    func testDefaultBindingsOwnTabButNotGrave() {
        let shortcuts = AppConfiguration().resolvedBindings().bindings.map(\.1)
        expect(SystemShortcuts.owned(by: shortcuts) == [1, 2])
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension SystemShortcutTests: Suite {
    static var tests: [Test<SystemShortcutTests>] { [
        ("testOnlyOwnedShortcutsAreTurnedOff", SystemShortcutTests.testOnlyOwnedShortcutsAreTurnedOff),
        ("testDefaultBindingsOwnTabButNotGrave", SystemShortcutTests.testDefaultBindingsOwnTabButNotGrave),
    ] }
}

/// The terminal actions (iTerm unless config.json's "terminalApp" says otherwise) have no
/// default key: iTerm's own hotkey covers opening it. They can still be bound in config.json.
struct TerminalKeyTests {
    func testDefaultsAndNoClash() {
        expect(Action.openTerminal.defaultShortcut.isEmpty && Action.newTerminalWindow.defaultShortcut.isEmpty)
        expect(Action.openTerminal.isTerminalAction && Action.newTerminalWindow.isTerminalAction)
        expect(!Action.allCases.contains { $0.isTerminalAction && ($0.isWorkspaceAction || $0.isFocusAction || $0.isSwitcherAction) })
        expect(AppConfiguration().validate().isEmpty)              // no key bound twice
        expect(SnapLayouts.plan(for: .openTerminal) == nil)
    }

    func testTerminalAppSetting() throws {
        expect(AppConfiguration().terminalApp == "com.googlecode.iterm2")
        let custom = try JSONDecoder().decode(AppConfiguration.self, from: Data(#"{"terminalApp":"com.apple.Terminal"}"#.utf8))
        expect(custom.terminalApp == "com.apple.Terminal")
        let blank = try JSONDecoder().decode(AppConfiguration.self, from: Data(#"{"terminalApp":""}"#.utf8))
        expect(blank.terminalApp == "com.googlecode.iterm2")
        // An old file without the key gets the default terminal app.
        let old = try JSONDecoder().decode(AppConfiguration.self, from: Data(#"{"bindings":{"snap.left":"ctrl+alt+left"}}"#.utf8))
        expect(old.terminalApp == "com.googlecode.iterm2" && old.bindings["app.terminal"] == "")
        // Bound in config.json, they show on the shortcut sheet.
        let bound = try JSONDecoder().decode(AppConfiguration.self, from: Data(#"{"bindings":{"app.terminal.newWindow":"ctrl+alt+cmd+t"}}"#.utf8))
        let b = Dictionary(uniqueKeysWithValues: bound.resolvedBindings().bindings.map { ($0.0, $0.1) })
        let rows = HelpSheet.sections(bindings: b, states: .init(cross: true, hover: false), gestures: false).flatMap(\.rows)
        expect(rows.contains { $0.text == "New terminal window" })
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension TerminalKeyTests: Suite {
    static var tests: [Test<TerminalKeyTests>] { [
        ("testDefaultsAndNoClash", TerminalKeyTests.testDefaultsAndNoClash),
        ("testTerminalAppSetting", TerminalKeyTests.testTerminalAppSetting),
    ] }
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

// Every test must be listed here — a method missing from this list never runs.
extension KeyRepeatTests: Suite {
    static var tests: [Test<KeyRepeatTests>] { [
        ("testWhichActionsRepeat", KeyRepeatTests.testWhichActionsRepeat),
    ] }
}
