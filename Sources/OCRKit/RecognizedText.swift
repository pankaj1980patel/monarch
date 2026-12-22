import Foundation

/// One piece of recognized text (Vision's observation, usually a line) with where it sits in the
/// picture, Vision style: a box in 0...1 with its origin at the bottom-left. `words` place each
/// word, for selecting text in place; empty when unknown.
public struct RecognizedItem: Sendable, Equatable, Codable {
    public var text: String
    public var x: Double, y: Double, width: Double, height: Double
    public var words: [RecognizedWord]
    public init(text: String, x: Double, y: Double, width: Double, height: Double, words: [RecognizedWord] = []) {
        self.text = text; self.x = x; self.y = y; self.width = width; self.height = height; self.words = words
    }

    /// The words, or the whole piece as one word when they aren't known.
    public var placedWords: [RecognizedWord] {
        words.isEmpty ? [RecognizedWord(text: text, x: x, y: y, width: width, height: height)] : words
    }
}

/// One recognized word, placed like `RecognizedItem`.
public struct RecognizedWord: Sendable, Equatable, Codable {
    public var text: String
    public var x: Double, y: Double, width: Double, height: Double
    public init(text: String, x: Double, y: Double, width: Double, height: Double) {
        self.text = text; self.x = x; self.y = y; self.width = width; self.height = height
    }
}
