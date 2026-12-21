import Foundation

extension StringProtocol {
    // Words that may be a sentence of their own, as an error's description is, inside a longer sentence that puts its
    // own period.
    public var clause: String {
        hasSuffix(".") ? String(dropLast()) : String(self)
    }
}
