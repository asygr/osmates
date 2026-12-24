import Foundation

extension Duration {
    public var spoken: String { Wording.english.duration(self) }
}
