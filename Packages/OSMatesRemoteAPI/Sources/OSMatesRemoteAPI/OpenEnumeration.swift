// The generator makes an open enumeration a struct of two optionals: `value1`, one of the known values, and `value2`,
// the text. Reading fills both, and its initializer only what it is given, so a value built with it alone equals no
// value that was read. Build one with these initializers instead.
public protocol OpenEnumeration: Hashable, Sendable {
    associatedtype Known: RawRepresentable, Sendable where Known.RawValue == String
    var value1: Known? { get }
    var value2: String? { get }
    init(value1: Known?, value2: String?)
}

extension OpenEnumeration {
    // Nil for a value of a later version.
    public var known: Known? { value1 }
    public var text: String { value2 ?? value1?.rawValue ?? "" }

    public init(_ known: Known) { self.init(value1: known, value2: known.rawValue) }
    public init(text: String) { self.init(value1: Known(rawValue: text), value2: text) }
}
