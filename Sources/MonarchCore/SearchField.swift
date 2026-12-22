/// The type-to-search field of the overview and App Exposé: the text, and whether ⌘A has
/// selected all of it (typing then replaces it, ⌫ clears it). Pure, so the keys can be checked.
public struct SearchField: Sendable, Equatable {
    public private(set) var query = ""
    public private(set) var selected = false

    public init(query: String = "") { self.query = query }

    public var isEmpty: Bool { query.isEmpty }

    /// A key meant for the search.
    public enum Key: Sendable, Equatable {
        case selectAll                                      // ⌘A
        case backspace(command: Bool, option: Bool)         // ⌫, ⌥⌫ last word, ⌘⌫ all
        case type(String)
    }

    /// What a key changed: the text (the list needs filtering again), only the selection
    /// highlight (the header redraws), or nothing.
    public enum Change: Sendable, Equatable { case none, selection, text }

    public mutating func handle(_ key: Key) -> Change {
        switch key {
        case .selectAll:
            guard !query.isEmpty, !selected else { return .none }
            selected = true
            return .selection
        case let .backspace(command, option):
            guard let q = AppExposeModel.editSearch(query, selected: selected, keyCode: KeyCodes.delete, command: command, option: option)
            else { return endSelection() }
            return replace(with: q)
        case let .type(s):
            return replace(with: AppExposeModel.typeInSearch(query, selected: selected, s))
        }
    }

    /// Any key that isn't for the search ends a select-all. Returns whether it was on.
    public mutating func endSelection() -> Change {
        guard selected else { return .none }
        selected = false
        return .selection
    }

    /// Sets the text (Esc clears it). True if it changed.
    public mutating func set(_ q: String) -> Bool {
        selected = false
        guard q != query else { return false }
        query = q
        return true
    }

    private mutating func replace(with q: String) -> Change {
        let wasSelected = selected
        selected = false
        guard q != query else { return wasSelected ? .selection : .none }
        query = q
        return .text
    }
}
