import Foundation

extension Contract {
    // The document for oasdiff, which compares only what a path leads to: a schema sent outside an operation gets one.
    public func comparable() throws -> Data {
        var root = root
        var paths = root["paths"] as? Object ?? [:]
        for (name, sender) in sentSchemas {
            let value: Object = [
                "type": "object", "required": ["value"],
                "properties": ["value": ["$ref": "#/components/schemas/\(name)"]],
            ]
            let body: Object = ["description": name, "content": ["application/json": ["schema": value]]]
            var operation: Object = ["operationId": "send\(name)", "responses": ["200": ["description": name]]]
            if sender == "mac" { operation["responses"] = ["200": body] } else { operation["requestBody"] = body }
            paths["/sent/\(name)"] = [sender == "mac" ? "get" : "post": operation]
        }
        root["paths"] = paths
        guard JSONSerialization.isValidJSONObject(root) else { throw NotADocument() }
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    // What oasdiff doesn't read: the document's own extensions, and codes that must stay.
    public func breaks(from old: Contract) -> [String] {
        let new = Dictionary(operations.map { ($0.id, $0) }) { first, _ in first }
        var breaks = old.problemCodes.subtracting(problemCodes).sorted().map { "ProblemCode: \($0) is gone" }
        for before in old.operations {
            guard let after = new[before.id] else {
                breaks.append("\(before.id): is gone")
                continue
            }
            for caller in before.callers.sorted() where !after.allows(caller) {
                breaks.append("\(before.id): \(caller) may no longer call it")
            }
            if before.isRepeatSafe, !after.isRepeatSafe { breaks.append("\(before.id): may no longer be sent twice") }
        }
        let known = old.questionMembers
        for (path, saysWhetherItWidens) in questionMembers.sorted(by: { $0.key < $1.key })
        where known[path] == nil && !saysWhetherItWidens {
            breaks.append(
                "\(path): an older app shows the question without it, so x-widens has to say if that matters")
        }
        return breaks
    }

    // Every member a question may have, by its path, and whether it has `x-widens`.
    private var questionMembers: [String: Bool] {
        var members: [String: Bool] = [:]
        func collect(_ schema: Object, at path: String, inside references: Set<String>) {
            var references = references
            if let reference = schema["$ref"] as? String, !references.insert(reference).inserted { return }
            let schema = resolve(schema)
            if let items = schema["items"] as? Object { collect(items, at: path, inside: references) }
            for (name, property) in schema["properties"] as? Object ?? [:] {
                guard let property = property as? Object else { continue }
                members["\(path).\(name)"] = property["x-widens"] is Bool
                collect(property, at: "\(path).\(name)", inside: references)
            }
        }
        collect(schemas["Question"] as? Object ?? [:], at: "Question", inside: [])
        return members
    }
}
