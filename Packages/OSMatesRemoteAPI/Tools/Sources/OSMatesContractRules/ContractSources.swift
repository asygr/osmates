// The Swift code the generator can't write, from the document's extensions.
extension Contract {
    private static let head = """
        // Written by scripts/build/remote-api.sh from openapi.yaml, do not modify.
        // swift-format-ignore-file

        """

    public var rulesSource: String {
        let rows = operations.sorted { $0.id < $1.id }.map { operation in
            let callers = operation.callers.sorted().map { ".\($0)" }.joined(separator: ", ")
            return "        \"\(operation.id)\": .init(risk: .\(operation.risk ?? ""), callers: [\(callers)], "
                + "isRepeatSafe: \(operation.isRepeatSafe)),"
        }
        return """
            \(Self.head)
            extension OperationRule {
                public static let all: [String: OperationRule] = [
            \(rows.joined(separator: "\n"))
                ]
            }

            """
    }

    // Open enumerations as the generator names them. A wrong name doesn't compile.
    public var openEnumerationsSource: String {
        var names: [String] = []
        func collect(_ schema: Object, named name: String) {
            guard schema["$ref"] == nil else { return }
            if let choices = schema["anyOf"] as? [Object], choices.count == 2, choices[0]["enum"] is [Any],
                Self.isAnyString(choices[1])
            {
                names.append(name)
            }
            if let items = schema["items"] as? Object { collect(items, named: "\(name)Payload") }
            for (property, child) in schema["properties"] as? Object ?? [:] {
                let part = property.prefix(1).uppercased() + property.dropFirst()
                if let child = child as? Object { collect(child, named: "\(name).\(part)Payload") }
            }
        }
        for (name, schema) in schemas { collect(schema as? Object ?? [:], named: "Components.Schemas.\(name)") }
        let conformances = names.sorted().map { "extension \($0): OpenEnumeration {}" }
        return "\(Self.head)\n\(conformances.joined(separator: "\n"))\n"
    }

    public var unimplementedSource: String {
        let functions = operations.sorted { $0.id < $1.id }.map { operation in
            let type = "Operations.\(operation.id.prefix(1).uppercased() + operation.id.dropFirst())"
            return "    public func \(operation.id)(_ input: \(type).Input) async throws -> \(type).Output "
                + "{ throw Unimplemented(operation: \"\(operation.id)\") }"
        }
        return """
            \(Self.head)
            import OSMatesRemoteAPI

            extension UnimplementedOperations {
            \(functions.joined(separator: "\n"))
            }

            """
    }

    // What the build plugin leaves for the tests: the document it passed.
    public static func checkedSource(path: String) -> String {
        "enum CheckedDocument { static let path = \(String(reflecting: path)) }\n"
    }
}
