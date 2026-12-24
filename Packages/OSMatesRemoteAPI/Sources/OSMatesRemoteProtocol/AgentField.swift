import Foundation
import HTTPTypes
import RawStructuredFieldValues

// The program behind `osmates mcp --mac`, as the calling Mac's osmatesd found it: a dictionary of RFC 9651 on every
// request to /mcp. MCP's own clientInfo is what a program says of itself, and decides nothing.
public struct AgentField: Hashable, Sendable {
    // How sure the calling Mac is. A guest's program and a cloud client can't come this way.
    public enum Identity: String, Sendable, CaseIterable {
        case signed
        case apple
        case adHoc
        case unsigned
        case unidentified
    }

    public struct Unusable: Error {}

    static let longestField = 12 * 1024
    static let longestKey = 4096
    static let longestText = 256

    public let identity: Identity
    // What tells one program from another on that Mac.
    public let key: String
    public let name: String
    public let signer: String?
    public let reportedName: String?

    // Takes out what can't be printed and cuts what is too long, as the field's reader would refuse it.
    public init(identity: Identity, key: String, name: String, signer: String? = nil, reportedName: String? = nil) {
        func shown(_ text: String) -> String {
            String(String.UnicodeScalarView(text.printable.unicodeScalars.prefix(Self.longestText)))
        }
        self.identity = identity
        self.key = key
        self.name = shown(name)
        self.signer = signer.map(shown).flatMap { $0.isEmpty ? nil : $0 }
        self.reportedName = reportedName.map(shown).flatMap { $0.isEmpty ? nil : $0 }
    }

    // Nil refuses the request: a missing or unnamed program gets no session.
    public init?(field: String?) {
        guard let field, field.utf8.count <= Self.longestField else { return nil }
        var parser = StructuredFieldValueParser(Array(field.utf8))
        guard let members = try? parser.parseDictionaryFieldValue(),
            case .item(let item) = members["identity"], case .token(let word) = item.rfc9651BareItem,
            let identity = Identity(rawValue: word)
        else { return nil }

        var texts: [String: String] = [:]
        for name in ["key", "name", "signer", "reported"] {
            guard let member = members[name] else { continue }
            guard case .item(let item) = member, case .displayString(let text) = item.rfc9651BareItem else {
                return nil
            }
            guard name == "key" || text.unicodeScalars.count <= Self.longestText else { return nil }
            texts[name] = text
        }
        guard let key = texts["key"], let name = texts["name"] else { return nil }
        self.init(identity: identity, key: key, name: name, signer: texts["signer"], reportedName: texts["reported"])
        guard isUsable else { return nil }
    }

    private var isUsable: Bool { (1...Self.longestKey).contains(key.utf8.count) && !name.isEmpty }

    public func field() throws -> String {
        var members: OrderedMap<String, ItemOrInnerList> = [:]
        func add(_ name: String, _ item: RFC9651BareItem) {
            members[name] = .item(Item(bareItem: item, parameters: [:]))
        }
        add("identity", .token(identity.rawValue))
        add("key", .displayString(key))
        add("name", .displayString(name))
        if let signer { add("signer", .displayString(signer)) }
        if let reportedName { add("reported", .displayString(reportedName)) }
        var serializer = StructuredFieldValueSerializer()
        let field = String(decoding: try serializer.writeDictionaryFieldValue(members), as: UTF8.self)
        guard isUsable, field.utf8.count <= Self.longestField else { throw Unusable() }
        return field
    }
}
