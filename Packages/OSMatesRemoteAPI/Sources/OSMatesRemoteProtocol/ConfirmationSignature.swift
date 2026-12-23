import CryptoKit
import Foundation
import HTTPTypes
import RawStructuredFieldValues

public enum ConfirmationError: Error, Hashable, Sendable {
    case missing
    case malformed
    // Asked for by, or signed for, another Mac.
    case otherMac
    case otherKey
    case otherNonce
    // Not over exactly the parts this request has to have signed.
    case otherParts
    case otherBody
    case badSignature
}

// RFC 9421 with ecdsa-p256-sha256, narrowed to one label, one tag and one list of parts.
public enum ConfirmationSignature {
    static let label = "osmates"

    // The Mac's ID is in the tag because one confirmation key serves every Mac: without it, one Mac could pass another's
    // nonce to the person and get a signature that the other one takes.
    static func tag(_ macID: String) -> String { "osmates-confirm:\(macID)" }

    // Without a key the nonce alone makes the request a single one. An operation that has no Idempotency-Key today can
    // so ask for a confirmation later, and an older app still signs it.
    static func parts(of request: HTTPRequest) -> [String] {
        ["@method", "@path", "@query"] + (request.headerFields[.idempotencyKey] == nil ? [] : ["idempotency-key"])
            + (request.headerFields[.contentDigest] == nil ? [] : ["content-digest"])
    }

    static func value(_ part: String, of request: HTTPRequest) -> String? {
        let target = request.path ?? "/"
        let query = target.firstIndex(of: "?")
        return switch part {
        case "@method": request.method.rawValue
        case "@path": String(target[..<(query ?? target.endIndex)])
        case "@query": query.map { String(target[$0...]) } ?? "?"
        default: HTTPField.Name(part).flatMap { request.headerFields[$0] }
        }
    }

    // Section 2.5.
    static func base(_ values: [(name: String, value: String)], _ input: InnerList) throws -> Data {
        var serializer = StructuredFieldValueSerializer()
        let parameters = String(decoding: try serializer.writeListFieldValue([.innerList(input)]), as: UTF8.self)
        let lines = values.map { "\"\($0.name)\": \($0.value)" } + ["\"@signature-params\": \(parameters)"]
        return Data(lines.joined(separator: "\n").utf8)
    }

    static func digest(_ body: Data) -> String {
        "sha-256=:\(Data(SHA256.hash(data: body)).base64EncodedString()):"
    }

    static func list(_ parts: [String], keyID: String, nonce: String, tag: String, created: Date?) -> InnerList {
        var parameters: OrderedMap<String, RFC9651BareItem> = [:]
        if let created { parameters["created"] = .integer(Int64(created.timeIntervalSince1970)) }
        parameters["keyid"] = .string(keyID)
        parameters["nonce"] = .string(nonce)
        parameters["tag"] = .string(tag)
        var list = BareInnerList()
        for part in parts { list.append(Item(bareItem: RFC9651BareItem.string(part), parameters: [:])) }
        return InnerList(bareInnerList: list, parameters: parameters)
    }

    static func member(_ field: String?) throws -> ItemOrInnerList {
        guard let field else { throw ConfirmationError.missing }
        var parser = StructuredFieldValueParser(Array(field.utf8))
        guard let member = try? parser.parseDictionaryFieldValue()[label] else { throw ConfirmationError.malformed }
        return member
    }

    static func input(_ field: String?) throws -> (list: InnerList, parts: [String]) {
        guard case .innerList(let list) = try member(field) else { throw ConfirmationError.malformed }
        // A part with a parameter, such as `;sf`, is another part, which nothing here signs.
        let parts = try list.bareInnerList.map { item in
            guard case .string(let part) = item.rfc9651BareItem, item.rfc9651Parameters.isEmpty else {
                throw ConfirmationError.malformed
            }
            return part
        }
        return (list, parts)
    }

    static func text(_ name: String, of list: InnerList) -> String? {
        if case .string(let text) = list.rfc9651Parameters[name] { text } else { nil }
    }

    // MARK: - The Mac

    // The Accept-Signature of a 401, section 5.1.
    public static func challenge(
        for request: HTTPRequest, hasBody: Bool, keyID: String, nonce: String, macID: String
    ) throws -> String {
        var request = request
        request.headerFields[.contentDigest] = hasBody ? "" : nil
        var serializer = StructuredFieldValueSerializer()
        let list = list(parts(of: request), keyID: keyID, nonce: nonce, tag: tag(macID), created: nil)
        return String(decoding: try serializer.writeDictionaryFieldValue([label: .innerList(list)]), as: UTF8.self)
    }

    // The nonce the signature is over, to look up what it was given for. It proves nothing before `verify`.
    public static func nonce(of request: HTTPRequest) throws -> String {
        guard let nonce = text("nonce", of: try input(request.headerFields[.signatureInput]).list) else {
            throw ConfirmationError.malformed
        }
        return nonce
    }

    // What a signed request claims, once the signature is over exactly the parts it has to be over. It proves nothing
    // before the key checks it.
    public struct Proof: Hashable, Sendable {
        public var nonce: String
        public var keyID: String
        public var macID: String
        public var signed: Data
        // The raw 64 bytes.
        public var signature: Data
    }

    public static func proof(of request: HTTPRequest, body: Data?) throws -> Proof {
        let (list, parts) = try input(request.headerFields[.signatureInput])
        guard Set(list.rfc9651Parameters.map(\.0)) == ["created", "keyid", "nonce", "tag"],
            case .integer = list.rfc9651Parameters["created"], let nonce = text("nonce", of: list),
            let keyID = text("keyid", of: list), let tag = text("tag", of: list)
        else { throw ConfirmationError.malformed }
        guard tag.hasPrefix(self.tag("")) else { throw ConfirmationError.otherMac }
        guard request.headerFields[.contentDigest] == body.map(digest) else { throw ConfirmationError.otherBody }
        guard parts == self.parts(of: request) else { throw ConfirmationError.otherParts }
        guard case .item(let item) = try member(request.headerFields[.signature]),
            case .undecodedByteSequence(let encoded) = item.rfc9651BareItem, let raw = Data(base64Encoded: encoded)
        else { throw ConfirmationError.malformed }
        return Proof(
            nonce: nonce, keyID: keyID, macID: String(tag.dropFirst(self.tag("").count)),
            signed: try base(values(parts, of: request), list), signature: raw)
    }

    public static func verify(
        _ request: HTTPRequest, body: Data?, nonce: String, macID: String, key: P256.Signing.PublicKey
    ) throws {
        let proof = try proof(of: request, body: body)
        guard proof.macID == macID else { throw ConfirmationError.otherMac }
        guard proof.keyID == key.thumbprint else { throw ConfirmationError.otherKey }
        guard proof.nonce == nonce else { throw ConfirmationError.otherNonce }
        guard let signature = try? P256.Signing.ECDSASignature(rawRepresentation: proof.signature) else {
            throw ConfirmationError.malformed
        }
        guard key.isValidSignature(signature, for: proof.signed) else { throw ConfirmationError.badSignature }
    }

    static func values(_ parts: [String], of request: HTTPRequest) throws -> [(name: String, value: String)] {
        try parts.map { part in
            guard let value = value(part, of: request) else { throw ConfirmationError.otherParts }
            return (part, value)
        }
    }

    // MARK: - The device

    // `sign` shows Face ID, Touch ID or the passcode, and gives the raw 64 bytes.
    public static func sign(
        _ request: inout HTTPRequest, body: Data?, answering challenge: String?, macID: String, keyID: String,
        at now: Date, sign: (Data) async throws -> Data
    ) async throws {
        let (asked, _) = try input(challenge)
        // What the pinned Mac is called is known here, so its word isn't taken for it.
        guard text("tag", of: asked) == tag(macID) else { throw ConfirmationError.otherMac }
        guard text("keyid", of: asked) == keyID else { throw ConfirmationError.otherKey }
        guard let nonce = text("nonce", of: asked) else { throw ConfirmationError.malformed }

        request.headerFields[.contentDigest] = body.map(digest)
        let parts = parts(of: request)
        let list = list(parts, keyID: keyID, nonce: nonce, tag: tag(macID), created: now)
        let raw = try await sign(base(values(parts, of: request), list))
        var serializer = StructuredFieldValueSerializer()
        request.headerFields[.signatureInput] = String(
            decoding: try serializer.writeDictionaryFieldValue([label: .innerList(list)]), as: UTF8.self)
        request.headerFields[.signature] = "\(label)=:\(raw.base64EncodedString()):"
    }
}
