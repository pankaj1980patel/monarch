import CoreGraphics
import Foundation
import MonarchCore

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

// Every test must be listed here — a method missing from this list never runs.
extension WindowTitleTests: Suite {
    static var tests: [Test<WindowTitleTests>] { [
        ("testEditorTitles", WindowTitleTests.testEditorTitles),
    ] }
}

struct WindowLabelTests {
    let code = "com.microsoft.VSCode"

    func testFolderInsteadOfAppName() {
        expect(WindowLabel.label(appName: "Code", bundleID: code, title: "auth.middleware.js — zujonow-api-server")
               == ("zujonow-api-server", "auth.middleware.js"))
        expect(WindowLabel.label(appName: "Code", bundleID: code, title: "a — b — monarch") == ("monarch", "a — b"))
    }

    func testTrailingAppNameIsNotTheFolder() {
        expect(WindowLabel.label(appName: "Code", bundleID: code, title: "main.swift — monarch — Visual Studio Code")
               == ("monarch", "main.swift"))
    }

    func testNoFolderKeepsAppName() {
        // One part: the folder alone (no file open), shown in bold instead of "Code".
        expect(WindowLabel.label(appName: "Code", bundleID: code, title: "vsdk-playground") == ("vsdk-playground", ""))
        expect(WindowLabel.label(appName: "Code", bundleID: code, title: "Welcome — Visual Studio Code") == ("Welcome", ""))
        expect(WindowLabel.label(appName: "Code", bundleID: code, title: "") == ("Code", ""))
    }

    func testOtherAppsUnchanged() {
        expect(WindowLabel.label(appName: "Google Chrome", bundleID: "com.google.Chrome", title: "a — b") == ("Google Chrome", "a — b"))
        expect(WindowLabel.label(appName: "Code", bundleID: nil, title: "a — b") == ("Code", "a — b"))
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension WindowLabelTests: Suite {
    static var tests: [Test<WindowLabelTests>] { [
        ("testFolderInsteadOfAppName", WindowLabelTests.testFolderInsteadOfAppName),
        ("testTrailingAppNameIsNotTheFolder", WindowLabelTests.testTrailingAppNameIsNotTheFolder),
        ("testNoFolderKeepsAppName", WindowLabelTests.testNoFolderKeepsAppName),
        ("testOtherAppsUnchanged", WindowLabelTests.testOtherAppsUnchanged),
    ] }
}
