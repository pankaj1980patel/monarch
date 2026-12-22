import CoreGraphics
import Foundation
import MonarchCore

/// Search in the overview and App Exposé: digits type once something has been typed.
struct SearchDigitTests {
    func testDigitsTypeOnceSearching() {
        expect(!AppExposeModel.digitTypes(query: "", shift: false))      // shows workspace / picks a card
        expect(AppExposeModel.digitTypes(query: "workspace ", shift: false))
        expect(!AppExposeModel.digitTypes(query: "chrome", shift: true)) // ⇧ digit still sends the window
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension SearchDigitTests: Suite {
    static var tests: [Test<SearchDigitTests>] { [
        ("testDigitsTypeOnceSearching", SearchDigitTests.testDigitsTypeOnceSearching),
    ] }
}
