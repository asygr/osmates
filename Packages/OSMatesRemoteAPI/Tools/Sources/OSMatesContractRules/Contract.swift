import Yams

// The remote API's OpenAPI document, with the extensions of its own that OpenAPI has no words for.
public struct Contract {
    typealias Object = [String: Any]

    struct Operation {
        var path: String
        var method: String
        var object: Object
        var parameters: [Object]

        var id: String { object["operationId"] as? String ?? "\(method.uppercased()) \(path)" }
        var risk: String? { object["x-risk"] as? String }
        var callers: Set<String> { Set(object["x-callers"] as? [String] ?? []) }
        var problems: [String] { object["x-problems"] as? [String] ?? [] }
        var isRepeatSafe: Bool { object["x-repeat"] as? String == "safe" }
        // A GET says it. Everything else changes something, which the trail always has.
        var isAudited: Bool { method != "get" || object["x-audited"] as? Bool == true }
        var responses: Object { object["responses"] as? Object ?? [:] }

        func takes(_ name: String) -> Bool { parameters.contains { $0["name"] as? String == name } }

        // A paired Mac may do what any device may.
        func allows(_ caller: String) -> Bool {
            callers.contains(caller) || (caller == "mac" && callers.contains("device"))
        }
    }

    public struct NotADocument: Error {}

    private static let methods: Set = ["get", "put", "post", "delete", "patch", "head", "options", "trace"]

    let root: Object
    private(set) var operations: [Operation] = []

    public init(yaml: String) throws {
        guard let root = try Yams.load(yaml: yaml) as? Object, let paths = root["paths"] as? Object else {
            throw NotADocument()
        }
        self.root = root
        for (path, item) in paths.sorted(by: { $0.key < $1.key }) {
            guard let item = item as? Object else { throw NotADocument() }
            let shared = item["parameters"] as? [Object] ?? []
            for (method, object) in item.sorted(by: { $0.key < $1.key }) where Self.methods.contains(method) {
                guard let object = object as? Object else { throw NotADocument() }
                let own = object["parameters"] as? [Object] ?? []
                operations.append(
                    Operation(path: path, method: method, object: object, parameters: (shared + own).map(resolve)))
            }
        }
    }

    var schemas: Object { (root["components"] as? Object)?["schemas"] as? Object ?? [:] }

    // What goes over the wire outside an operation's own bodies: an event, or what a signed token holds.
    var sentSchemas: [(name: String, sender: String)] {
        schemas.sorted { $0.key < $1.key }.compactMap { name, schema in
            ((schema as? Object)?["x-sent-by"] as? String).map { (name, $0) }
        }
    }

    // Those neither an operation nor a sent schema leads to.
    var unreachedSchemas: [String] {
        var found = references(in: root["paths"] as Any)
        found += sentSchemas.map { "#/components/schemas/\($0.name)" }
        var reached: Set<String> = []
        while let reference = found.popLast() {
            guard reached.insert(reference).inserted else { continue }
            found += references(in: value(at: reference) as Any)
        }
        return schemas.keys.filter { !reached.contains("#/components/schemas/\($0)") }.sorted()
    }

    private func references(in value: Any) -> [String] {
        if let list = value as? [Any] { return list.flatMap(references) }
        guard let object = value as? Object else { return [] }
        let own = (object["$ref"] as? String).map { [$0] } ?? []
        return own + object.values.flatMap(references)
    }

    private func value(at reference: String) -> Any? {
        reference.dropFirst(2).split(separator: "/").reduce(root) { ($0 as? Object)?[String($1)] }
    }

    var problemCodes: Set<String> { Set(Self.values(of: schemas["ProblemCode"] as? Object ?? [:])) }

    func resolve(_ object: Object) -> Object {
        var object = object
        var followed: Set<String> = []
        while let reference = object["$ref"] as? String {
            guard reference.hasPrefix("#/"), followed.insert(reference).inserted else { return [:] }
            object = value(at: reference) as? Object ?? [:]
        }
        return object
    }

    // The media types of a request body or a response, with their schemas as they stand, references unresolved.
    func content(of body: Any?) -> [(type: String, schema: Object?)] {
        let content = resolve(body as? Object ?? [:])["content"] as? Object ?? [:]
        return content.sorted { $0.key < $1.key }.map { ($0.key, ($0.value as? Object)?["schema"] as? Object) }
    }

    // Every schema under one, itself first, each reference followed once. `visit` answers whether to go on below it.
    func walk(_ schema: Object, at path: String, visit: (Object, String) -> Bool) {
        var followed: Set<String> = []
        walk(schema, at: path, followed: &followed, visit: visit)
    }

    private func walk(
        _ schema: Object, at path: String, followed: inout Set<String>, visit: (Object, String) -> Bool
    ) {
        if let reference = schema["$ref"] as? String, !followed.insert(reference).inserted { return }
        let schema = resolve(schema)
        guard visit(schema, path) else { return }
        for (name, property) in (schema["properties"] as? Object ?? [:]).sorted(by: { $0.key < $1.key }) {
            walk(property as? Object ?? [:], at: "\(path).\(name)", followed: &followed, visit: visit)
        }
        for key in ["items", "additionalProperties"] {
            guard let child = schema[key] as? Object else { continue }
            walk(child, at: path, followed: &followed, visit: visit)
        }
        for key in ["anyOf", "allOf", "oneOf"] {
            for child in schema[key] as? [Object] ?? [] {
                walk(child, at: path, followed: &followed, visit: visit)
            }
        }
    }

    static func values(of schema: Object) -> [String] {
        (schema["anyOf"] as? [Object] ?? [schema]).flatMap { $0["enum"] as? [String] ?? [] }
    }

    static func isAnyString(_ schema: Object) -> Bool { schema.count == 1 && schema["type"] as? String == "string" }
}
