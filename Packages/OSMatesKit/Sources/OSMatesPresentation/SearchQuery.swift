import Foundation

extension String {
    // For matching, never for display: đ, ł and ø are letters of their own, which no diacritic option folds.
    public var foldedForSearch: String {
        guard utf8.contains(where: { $0 >= 0x80 }) else { return self }
        return applyingTransform(StringTransform("Latin-ASCII"), reverse: false) ?? self
    }
}

// What a person types in a search field: its words, each of which must be in one of the fields the list names, compared
// as Finder compares them, without regard to case or diacritics.
public struct SearchQuery: Hashable, Sendable {
    public let words: [String]

    public init(_ text: String) {
        words = text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    public var isEmpty: Bool {
        words.isEmpty
    }

    // A field that is nil is one the row does not show.
    public func matches(_ fields: [String?]) -> Bool {
        guard !isEmpty else { return true }
        let shown = fields.compactMap { $0?.foldedForSearch }
        return words.allSatisfy { word in
            let word = word.foldedForSearch
            return shown.contains { $0.localizedStandardContains(word) }
        }
    }
}
