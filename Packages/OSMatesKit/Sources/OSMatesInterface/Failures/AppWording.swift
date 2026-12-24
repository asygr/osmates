import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation

extension Wording {
    // This module's catalog holds the translations of OSMatesCore's sentences too (ADR-0275).
    public static let app = Wording(bundle: .module, locale: .current)
}

extension Explanation {
    // In the language of the person who reads.
    public var shown: Explanation { explanation(in: .app) }
}

extension SnapshotRecord {
    public var shownName: String { name(in: .app) }
}

extension RecoverableFailure {
    public var shownSuggestion: String { explanation.shown.description }
}
