import Foundation
import MonarchCore

/// ⌃⌥ P / ⌥⌘ P: pinned windows and how the state keeps them.
struct PinTests {
    func testToggleAndSwitchKinds() {
        var s = WorkspaceState()
        expect(s.pins == nil)
        expect(s.togglePin(7, .workspace) == .workspace)
        expect(s.pin(of: 7) == .workspace && s.globallyPinned.isEmpty)
        expect(s.togglePin(7, .global) == .global)                      // the other kind replaces it
        expect(s.globallyPinned == [7])
        expect(s.togglePin(7, .global) == nil)                          // same kind again: unpinned
        expect(s.pins == nil)                                           // nothing left: not saved
    }

    func testClearedOnCloseAndNewBoot() {
        var s = WorkspaceState()
        s.adopt(boot: "A")
        s.togglePin(3, .global); s.togglePin(4, .workspace)
        expect(s.setPin(3, nil) && !s.setPin(3, nil))                   // closed: changed once
        expect(s.pinned == [4])
        s.adopt(boot: "B")                                              // ids mean other windows now
        expect(s.pins == nil)
    }

    func testOlderFilesDecode() throws {
        let old = #"{"active":{},"hidden":{}}"#.data(using: .utf8)!
        let s = try JSONDecoder().decode(WorkspaceState.self, from: old)
        expect(s.pins == nil)
        var t = WorkspaceState(); t.togglePin(9, .global)
        let back = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(t))
        expect(back.pin(of: 9) == .global)
    }
}

/// Search in the overview and App Exposé: digits type once something has been typed.
struct SearchDigitTests {
    func testDigitsTypeOnceSearching() {
        expect(!AppExposeModel.digitTypes(query: "", shift: false))      // shows workspace / picks a card
        expect(AppExposeModel.digitTypes(query: "workspace ", shift: false))
        expect(!AppExposeModel.digitTypes(query: "chrome", shift: true)) // ⇧ digit still sends the window
    }
}
