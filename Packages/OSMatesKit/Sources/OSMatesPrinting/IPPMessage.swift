// IPP's messages as RFC 8010 encodes them. A message is the guest's: names, values and depth are bounded before they
// are kept.
struct IPPValue: Hashable, Sendable {
    enum Content: Hashable, Sendable {
        case bytes([UInt8])
        case collection([IPPAttribute])
    }

    var tag: UInt8
    var content: Content

    init(tag: UInt8, content: Content) {
        self.tag = tag
        self.content = content
    }

    static func integer(_ value: Int32) -> IPPValue { number(0x21, value) }
    static func boolean(_ value: Bool) -> IPPValue { IPPValue(tag: 0x22, content: .bytes([value ? 1 : 0])) }
    static func enumeration(_ value: Int32) -> IPPValue { number(0x23, value) }
    static func resolution(_ dotsPerInch: Int32) -> IPPValue {
        IPPValue(tag: 0x32, content: .bytes(bigEndian(dotsPerInch) + bigEndian(dotsPerInch) + [3]))
    }
    static func range(_ range: ClosedRange<Int32>) -> IPPValue {
        IPPValue(tag: 0x33, content: .bytes(bigEndian(range.lowerBound) + bigEndian(range.upperBound)))
    }
    static func dateTime(_ value: [UInt8]) -> IPPValue { IPPValue(tag: 0x31, content: .bytes(value)) }
    static func collection(_ members: [IPPAttribute]) -> IPPValue { IPPValue(tag: 0x34, content: .collection(members)) }
    // RFC 8010 3.8: a time that has not come.
    static let notYet = IPPValue(tag: 0x13, content: .bytes([]))
    static func text(_ value: String) -> IPPValue { string(0x41, value, limit: 1023) }
    static func name(_ value: String) -> IPPValue { string(0x42, value, limit: 255) }
    static func keyword(_ value: String) -> IPPValue { string(0x44, value, limit: 255) }
    static func uri(_ value: String) -> IPPValue { string(0x45, value, limit: 1023) }
    static func charset(_ value: String) -> IPPValue { string(0x47, value, limit: 63) }
    static func language(_ value: String) -> IPPValue { string(0x48, value, limit: 63) }
    static func mimeType(_ value: String) -> IPPValue { string(0x49, value, limit: 255) }

    // Cut between characters where IPP's syntax ends it (RFC 8011 5.1).
    private static func string(_ tag: UInt8, _ value: String, limit: Int) -> IPPValue {
        var kept = value
        while kept.utf8.count > limit { kept.removeLast() }
        return IPPValue(tag: tag, content: .bytes(Array(kept.utf8)))
    }

    private static func number(_ tag: UInt8, _ value: Int32) -> IPPValue {
        IPPValue(tag: tag, content: .bytes(bigEndian(value)))
    }

    private static func bigEndian(_ value: Int32) -> [UInt8] {
        withUnsafeBytes(of: value.bigEndian) { Array($0) }
    }

    var bytes: [UInt8]? {
        if case .bytes(let bytes) = content { bytes } else { nil }
    }

    var members: [IPPAttribute]? {
        if case .collection(let members) = content { members } else { nil }
    }

    // An integer or an enum.
    var number: Int32? {
        guard tag == 0x21 || tag == 0x23, let bytes, bytes.count == 4 else { return nil }
        return Int32(bitPattern: bytes.reduce(0) { $0 << 8 | UInt32($1) })
    }

    var flag: Bool? {
        guard tag == 0x22, let bytes, bytes.count == 1 else { return nil }
        return bytes[0] == 1
    }

    // A character string; text and names with a language carry it before them (RFC 8010 3.9).
    var string: String? {
        guard let bytes else { return nil }
        switch tag {
        case 0x41...0x49: return String(decoding: bytes, as: UTF8.self)
        case 0x35, 0x36:
            guard let language = Self.counted(bytes[...]), let value = Self.counted(language.rest), value.rest.isEmpty
            else { return nil }
            return String(decoding: value.taken, as: UTF8.self)
        default: return nil
        }
    }

    private static func counted(_ bytes: ArraySlice<UInt8>) -> (taken: ArraySlice<UInt8>, rest: ArraySlice<UInt8>)? {
        guard bytes.count >= 2 else { return nil }
        let count = Int(bytes[bytes.startIndex]) << 8 | Int(bytes[bytes.startIndex + 1])
        let rest = bytes.dropFirst(2)
        guard rest.count >= count else { return nil }
        return (rest.prefix(count), rest.dropFirst(count))
    }
}

struct IPPAttribute: Hashable, Sendable {
    var name: String
    var values: [IPPValue]

    init(_ name: String, _ values: [IPPValue]) {
        self.name = name
        self.values = values
    }

    init(_ name: String, _ value: IPPValue) {
        self.init(name, [value])
    }
}

struct IPPGroup: Hashable, Sendable {
    static let operation: UInt8 = 0x01
    static let job: UInt8 = 0x02
    static let printer: UInt8 = 0x04
    static let unsupported: UInt8 = 0x05

    var tag: UInt8
    var attributes: [IPPAttribute]

    init(_ tag: UInt8, _ attributes: [IPPAttribute]) {
        self.tag = tag
        self.attributes = attributes
    }

    subscript(_ name: String) -> IPPAttribute? {
        attributes.first { $0.name == name }
    }
}

// A request or an answer without its document; `code` is the operation or the status.
struct IPPMessage: Hashable, Sendable {
    var major: UInt8
    var minor: UInt8
    var code: UInt16
    var requestID: Int32
    var groups: [IPPGroup]

    func first(_ tag: UInt8) -> IPPGroup? {
        groups.first { $0.tag == tag }
    }

    func encoded() -> [UInt8] {
        var out = [major, minor]
        out.append(contentsOf: Self.short(Int(code)))
        out.append(contentsOf: withUnsafeBytes(of: requestID.bigEndian) { Array($0) })
        for group in groups {
            out.append(group.tag)
            for attribute in group.attributes {
                Self.write(attribute, to: &out)
            }
        }
        out.append(0x03)
        return out
    }

    private static func write(_ attribute: IPPAttribute, to out: inout [UInt8]) {
        for (index, value) in attribute.values.enumerated() {
            write(value, named: index == 0 ? attribute.name : "", to: &out)
        }
    }

    // A collection is its members between two tags, each member's name a value of its own (RFC 8010 3.1.6).
    private static func write(_ value: IPPValue, named name: String, to out: inout [UInt8]) {
        out.append(value.tag)
        out.append(contentsOf: short(name.utf8.count))
        out.append(contentsOf: name.utf8)
        switch value.content {
        case .bytes(let bytes):
            out.append(contentsOf: short(bytes.count))
            out.append(contentsOf: bytes)
        case .collection(let members):
            out.append(contentsOf: [0, 0])
            for member in members {
                out.append(contentsOf: [0x4A, 0, 0])
                out.append(contentsOf: short(member.name.utf8.count))
                out.append(contentsOf: member.name.utf8)
                for value in member.values {
                    write(value, named: "", to: &out)
                }
            }
            out.append(contentsOf: [0x37, 0, 0, 0, 0])
        }
    }

    private static func short(_ count: Int) -> [UInt8] {
        [UInt8(truncatingIfNeeded: count >> 8), UInt8(truncatingIfNeeded: count)]
    }
}

enum IPPRefusal: Error, Hashable, Sendable {
    case malformed(String)
    case tooLarge
}

// A message read as it arrives; each byte is looked at once, however small the pieces.
struct IPPDecoder: Sendable {
    static let maximumBytes = 64 * 1024
    static let maximumItems = 2000
    static let maximumDepth = 4
    static let maximumName = 255
    static let maximumValue = 32767

    private struct OpenCollection: Sendable {
        var members: [IPPAttribute] = []
    }

    private var pending: [UInt8] = []
    private var position = 0
    private var total = 0
    private var items = 0
    private var message: IPPMessage?
    private var open: [OpenCollection] = []

    // The message once `bytes` ends it, and what of them follows it: the document.
    mutating func feed(_ bytes: ArraySlice<UInt8>) throws(IPPRefusal) -> (message: IPPMessage, rest: [UInt8])? {
        pending.append(contentsOf: bytes)
        defer { compact() }
        if message == nil {
            guard let header = take(8) else { return nil }
            message = IPPMessage(
                major: header[0], minor: header[1], code: UInt16(header[2]) << 8 | UInt16(header[3]),
                requestID: Int32(bitPattern: header[4..<8].reduce(0) { $0 << 8 | UInt32($1) }), groups: [])
        }
        while position < pending.count {
            guard total < Self.maximumBytes else { throw .tooLarge }
            let tag = pending[position]
            if tag < 0x10 {
                guard open.isEmpty else { throw .malformed("a collection has no end") }
                guard tag != 0 else { throw .malformed("a group has the reserved tag 0") }
                advance(1)
                if tag == 0x03, let whole = message {
                    let rest = Array(pending[position...])
                    pending = []
                    position = 0
                    return (whole, rest)
                }
                try count()
                message?.groups.append(IPPGroup(tag, []))
                continue
            }
            guard let (name, value, length) = try item() else { return nil }
            advance(length)
            try count()
            try add(tag, name: name, value: value)
        }
        return nil
    }

    private mutating func count() throws(IPPRefusal) {
        items += 1
        guard items <= Self.maximumItems else { throw .tooLarge }
    }

    private mutating func advance(_ count: Int) {
        position += count
        total += count
    }

    private mutating func take(_ count: Int) -> [UInt8]? {
        guard pending.count - position >= count else { return nil }
        defer { advance(count) }
        return Array(pending[position..<position + count])
    }

    // What is held never grows past one unfinished item.
    private mutating func compact() {
        guard position > 0 else { return }
        pending.removeFirst(position)
        position = 0
    }

    // The item at `position`, nil while it is not whole.
    private func item() throws(IPPRefusal) -> (name: [UInt8], value: [UInt8], length: Int)? {
        let held = pending.count - position
        guard held >= 3 else { return nil }
        let nameCount = short(at: position + 1)
        guard nameCount <= Self.maximumName else { throw .malformed("a name is longer than 255 bytes") }
        guard held >= 5 + nameCount else { return nil }
        let nameStart = position + 3
        let valueCount = short(at: nameStart + nameCount)
        guard valueCount <= Self.maximumValue else { throw .malformed("a value is longer than 32767 bytes") }
        let valueStart = nameStart + nameCount + 2
        guard total + 5 + nameCount + valueCount <= Self.maximumBytes else { throw .tooLarge }
        guard pending.count - valueStart >= valueCount else { return nil }
        return (
            Array(pending[nameStart..<nameStart + nameCount]), Array(pending[valueStart..<valueStart + valueCount]),
            5 + nameCount + valueCount
        )
    }

    private func short(at index: Int) -> Int {
        Int(pending[index]) << 8 | Int(pending[index + 1])
    }

    private mutating func add(_ tag: UInt8, name: [UInt8], value: [UInt8]) throws(IPPRefusal) {
        guard name.allSatisfy({ (0x21...0x7E).contains($0) }) else { throw .malformed("a name is not one") }
        switch tag {
        case 0x34:
            guard value.isEmpty else { throw .malformed("a collection starts with a value") }
            guard open.count < Self.maximumDepth else { throw .malformed("collections are nested too deep") }
            try place(IPPValue(tag: tag, content: .collection([])), name: name)
            open.append(OpenCollection())
        case 0x4A:
            guard !open.isEmpty, name.isEmpty, !value.isEmpty, value.count <= Self.maximumName,
                value.allSatisfy({ (0x21...0x7E).contains($0) })
            else { throw .malformed("a member's name is out of place") }
            open[open.count - 1].members.append(IPPAttribute(String(decoding: value, as: UTF8.self), []))
        case 0x37:
            guard name.isEmpty, value.isEmpty, let ended = open.popLast(),
                ended.members.allSatisfy({ !$0.values.isEmpty })
            else { throw .malformed("a collection ends out of place") }
            close(ended.members)
        default:
            try place(IPPValue(tag: tag, content: .bytes(value)), name: name)
        }
    }

    // A value without a name is one more of the attribute before it (RFC 8010 3.1.5).
    private mutating func place(_ value: IPPValue, name: [UInt8]) throws(IPPRefusal) {
        if !open.isEmpty {
            let index = open[open.count - 1].members.count - 1
            guard name.isEmpty, index >= 0 else { throw .malformed("a member has no name") }
            open[open.count - 1].members[index].values.append(value)
            return
        }
        guard let group = message.map({ $0.groups.count - 1 }), group >= 0 else {
            throw .malformed("an attribute has no group")
        }
        if name.isEmpty {
            guard let last = message.map({ $0.groups[group].attributes.count - 1 }), last >= 0 else {
                throw .malformed("a value has no attribute")
            }
            message?.groups[group].attributes[last].values.append(value)
        } else {
            message?.groups[group].attributes.append(IPPAttribute(String(decoding: name, as: UTF8.self), [value]))
        }
    }

    // The members of the collection that ended, in the place its start took.
    private mutating func close(_ members: [IPPAttribute]) {
        let value = IPPValue(tag: 0x34, content: .collection(members))
        if !open.isEmpty {
            let index = open[open.count - 1].members.count - 1
            open[open.count - 1].members[index].values.removeLast()
            open[open.count - 1].members[index].values.append(value)
            return
        }
        guard let group = message.map({ $0.groups.count - 1 }),
            let last = message.map({ $0.groups[group].attributes.count - 1 })
        else { return }
        message?.groups[group].attributes[last].values.removeLast()
        message?.groups[group].attributes[last].values.append(value)
    }
}
