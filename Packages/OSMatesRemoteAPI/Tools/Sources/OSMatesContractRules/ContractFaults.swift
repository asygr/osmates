// The rules docs/remote-protocol.md states for the document itself.
extension Contract {
    static let risks: Set = ["none", "confirm"]
    static let callerKinds: Set = ["anyone", "device", "mac", "watch", "browser"]

    public var faults: [String] {
        let codes = problemCodes
        var ids: Set<String> = []
        return operations.flatMap { operation in
            var faults: [String] = []
            func check(_ holds: Bool, _ words: String) { if !holds { faults.append("\(operation.id): \(words)") } }

            check(operation.object["operationId"] is String, "has no operationId")
            check(ids.insert(operation.id).inserted, "its operationId is taken")
            check(operation.path == "/hello" || operation.path.hasPrefix("/v1/"), "isn't under /v1")
            check(operation.risk.map(Self.risks.contains) == true, "x-risk must be none or confirm")
            check(
                !operation.callers.isEmpty && Self.callerKinds.isSuperset(of: operation.callers),
                "x-callers must name who may call it")
            if operation.method == "get" {
                check(operation.object["x-audited"] is Bool, "x-audited must say whether the audit trail has it")
            } else {
                check(operation.object["x-audited"] == nil, "only a GET has x-audited, the trail has every other one")
            }
            for code in operation.problems { check(codes.contains(code), "\(code) isn't in ProblemCode") }

            let needsKey = operation.method == "post" || operation.risk == "confirm"
            check(!needsKey || operation.isRepeatSafe || operation.takes("Idempotency-Key"), "needs an Idempotency-Key")
            let bodies = content(of: operation.object["requestBody"])
            if operation.risk == "confirm" {
                check(operation.method != "get", "a GET can't need a confirmation")
                check(
                    operation.callers.isDisjoint(with: ["anyone", "watch"]), "a caller that can't confirm may call it")
                check(
                    !bodies.contains { $0.type == "application/octet-stream" },
                    "a stream can't be sent again with a confirmation")
            }
            for body in bodies where body.type.hasSuffix("json") {
                faults += openObjects(in: body.schema ?? [:], at: "\(operation.id) \(body.type)")
            }
            return faults + responseFaults(of: operation)
        } + sentSchemaFaults + enumerationFaults(in: root, at: "#") + namelessItems(in: root, at: "#")
    }

    // Without x-sent-by neither these rules nor a comparison would see the schema.
    private var sentSchemaFaults: [String] {
        unreachedSchemas.map { "\($0): no operation has it, so x-sent-by must name who sends it" }
            + sentSchemas.flatMap { name, sender in
                let schema: Object = ["$ref": "#/components/schemas/\(name)"]
                return switch sender {
                case "mac": closedEnumerations(in: schema, at: name)
                case "device": openObjects(in: schema, at: name)
                default: ["\(name): x-sent-by must be mac or device"]
                }
            }
    }

    private func responseFaults(of operation: Operation) -> [String] {
        var faults: [String] = []
        func check(_ holds: Bool, _ words: String) { if !holds { faults.append("\(operation.id): \(words)") } }

        let fallback = operation.responses["default"] as? Object
        check(fallback?["$ref"] as? String == "#/components/responses/Problem", "its default answer isn't a Problem")
        for status in ["403", "407"] {
            check(operation.responses[status] == nil, "\(status) never reaches a client over mutual TLS")
        }
        for (status, response) in operation.responses.sorted(by: { $0.key < $1.key }) where status.hasPrefix("2") {
            for body in content(of: response) where body.type.hasSuffix("json") {
                let schema = resolve(body.schema ?? [:])
                check(schema["type"] as? String == "object", "answers with something that can't gain a field")
                faults += closedEnumerations(in: schema, at: "\(operation.id) answer")
                let properties = schema["properties"] as? Object ?? [:]
                guard properties["items"] != nil else { continue }
                check(
                    properties["nextCursor"] != nil && operation.takes("limit") && operation.takes("cursor"),
                    "its list has no pages")
            }
        }
        return faults
    }

    private func closedEnumerations(in schema: Object, at path: String) -> [String] {
        var faults: [String] = []
        walk(schema, at: path) { schema, path in
            if schema["x-closed"] as? Bool == true {
                faults.append("\(path): is closed, so an old reader fails on a new value")
            }
            return true
        }
        return faults
    }

    // The generated server drops a member it doesn't know unless the object says that there are no others.
    private func openObjects(in schema: Object, at path: String) -> [String] {
        var faults: [String] = []
        walk(schema, at: path) { schema, path in
            guard schema["x-open"] as? Bool != true else { return false }
            if schema["type"] as? String == "object", schema["additionalProperties"] as? Bool != false {
                faults.append("\(path): an older Mac drops a later app's option")
            }
            return true
        }
        return faults
    }

    // The generator would call it SomethingPayloadPayload, and naming it later breaks every source that uses it.
    private func namelessItems(in value: Any, at path: String) -> [String] {
        if let list = value as? [Any] {
            return list.enumerated().flatMap { namelessItems(in: $1, at: "\(path)/\($0)") }
        }
        guard let object = value as? Object else { return [] }
        let isNameless =
            object["type"] as? String == "array" && (object["items"] as? Object)?["properties"] != nil
        return (isNameless ? ["\(path): its items need a schema with a name"] : [])
            + object.sorted { $0.key < $1.key }.flatMap { namelessItems(in: $1, at: "\(path)/\($0)") }
    }

    // An enumeration without `x-closed` has to sit in an anyOf next to a plain string.
    private func enumerationFaults(in value: Any, at path: String, isOpen: Bool = false) -> [String] {
        if let list = value as? [Any] {
            let isOpen = path.hasSuffix("/anyOf") && list.contains { ($0 as? Object).map(Self.isAnyString) == true }
            return list.enumerated().flatMap { enumerationFaults(in: $1, at: "\(path)/\($0)", isOpen: isOpen) }
        }
        guard let object = value as? Object else { return [] }
        var faults: [String] = []
        if let values = object["enum"] as? [Any] {
            if !isOpen, object["x-closed"] as? Bool != true {
                faults.append("\(path): an old reader fails on a new value")
            }
            // Only the schemas' own get their OpenEnumeration conformance written.
            if isOpen, !path.hasPrefix("#/components/schemas/") {
                faults.append("\(path): an open enumeration needs a schema with a name")
            }
            // The generator makes a known value optional, where Swift reads `.none` as nil.
            if values.contains(where: { $0 as? String == "none" }) {
                faults.append("\(path): none reads as nil in Swift")
            }
        }
        for (key, child) in object.sorted(by: { $0.key < $1.key }) {
            faults += enumerationFaults(in: child, at: "\(path)/\(key)")
        }
        return faults
    }
}
