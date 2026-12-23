import Foundation
import OSMatesContractRules
import Testing

@Suite(.timeLimit(.minutes(1))) struct ContractRulesTests {
    let text: String

    init() throws { text = try String(contentsOf: URL(filePath: CheckedDocument.path), encoding: .utf8) }

    func replacing(_ old: String, with new: String, after marker: String) throws -> String {
        let start = try #require(text.range(of: marker)?.lowerBound)
        let found = try #require(text[start...].range(of: old))
        return text.replacingCharacters(in: found, with: new)
    }

    func faults(_ old: String, _ new: String, after marker: String) throws -> [String] {
        try Contract(yaml: replacing(old, with: new, after: marker)).faults
    }

    @Test func theDocumentFollowsItsRules() throws { #expect(try Contract(yaml: text).faults == []) }

    static let start = "operationId: startMachine\n"

    @Test(arguments: [
        (
            "      x-risk: none\n", "", start,
            "startMachine: x-risk must be none or confirm"
        ),
        ("x-risk: none", "x-risk: some", start, "startMachine: x-risk must be none or confirm"),
        (
            "      x-callers: [device, browser]\n", "", start,
            "startMachine: x-callers must name who may call it"
        ),
        ("x-callers: [device", "x-callers: [phone", start, "startMachine: x-callers must name who may call it"),
        (
            "      x-audited: true\n", "", "operationId: getClipboard\n",
            "getClipboard: x-audited must say whether the audit trail has it"
        ),
        (
            "x-audited: false", "x-audited: maybe", "operationId: getMac\n",
            "getMac: x-audited must say whether the audit trail has it"
        ),
        (
            "x-risk: none", "x-risk: none\n      x-audited: false", start,
            "startMachine: only a GET has x-audited, the trail has every other one"
        ),
        (
            "      parameters: [{ $ref: \"#/components/parameters/IdempotencyKey\" }]\n", "", start,
            "startMachine: needs an Idempotency-Key"
        ),
        ("machineInUse", "machineInYouse", start, "startMachine: machineInYouse isn't in ProblemCode"),
        (
            "        default:", "        \"403\": { description: No. }\n        default:", start,
            "startMachine: 403 never reaches a client over mutual TLS"
        ),
        (
            "x-callers: [device", "x-callers: [watch, device", "operationId: deleteMachine\n",
            "deleteMachine: a caller that can't confirm may call it"
        ),
        (
            "x-risk: none", "x-risk: confirm", "operationId: uploadFile\n",
            "uploadFile: a stream can't be sent again with a confirmation"
        ),
        ("        nextCursor: { type: string }\n", "", "    MachinePage:\n", "listMachines: its list has no pages"),
        (
            "        - type: string\n    System:", "    System:", "    MachineState:\n",
            "#/components/schemas/MachineState/anyOf/0: an old reader fails on a new value"
        ),
        (
            "      additionalProperties: false\n", "", "    CloneRequest:\n",
            "cloneMachine application/json: an older Mac drops a later app's option"
        ),
        (
            "{ $ref: \"#/components/schemas/QuestionEntry\" }",
            "{ type: object, properties: { id: { type: integer } } }",
            "    QuestionPage:\n",
            "#/components/schemas/QuestionPage/properties/items: its items need a schema with a name"
        ),
        (
            "[ordinary, confirm]", "[none, confirm]", "    Risk:\n",
            "#/components/schemas/Risk/anyOf/0: none reads as nil in Swift"
        ),
        (
            "schema: { type: string, x-closed: true, enum: [small, full], default: small }",
            "schema: { anyOf: [{ type: string, enum: [small, full] }, { type: string }] }",
            "operationId: getSnapshotPicture\n",
            "#/paths//v1/machines/{machineId}/snapshots/{snapshotId}/picture/get/parameters/1/schema/anyOf/0: "
                + "an open enumeration needs a schema with a name"
        ),
        (
            "      operationId: startMachine\n", "", "/v1/machines/{machineId}/start:\n",
            "POST /v1/machines/{machineId}/start: has no operationId"
        ),
        (start, "operationId: getHello\n", "/v1/machines/{machineId}/start:\n", "getHello: its operationId is taken"),
        ("/v1/mac:", "/v2/mac:", "paths:\n", "getMac: isn't under /v1"),
        (
            "x-risk: none\n      x-callers: [device, watch, browser]",
            "x-risk: confirm\n      x-repeat: safe\n      x-callers: [device]", "operationId: getMac\n",
            "getMac: a GET can't need a confirmation"
        ),
        (
            "default: { $ref: \"#/components/responses/Problem\" }", "default: { description: No. }", start,
            "startMachine: its default answer isn't a Problem"
        ),
        (
            "schema: { $ref: \"#/components/schemas/Job\" }", "schema: { type: array, items: { type: string } }",
            "operationId: getJob\n", "getJob: answers with something that can't gain a field"
        ),
        (
            "      x-sent-by: mac\n", "", "    QuestionClaims:\n",
            "QuestionClaims: no operation has it, so x-sent-by must name who sends it"
        ),
        ("x-sent-by: mac", "x-sent-by: watch", "    Event:\n", "Event: x-sent-by must be mac or device"),
        (
            "      additionalProperties: false\n", "", "    AnswerClaims:\n",
            "AnswerClaims: an older Mac drops a later app's option"
        ),
        (
            "        iat: {", "        kind: { type: string, x-closed: true, enum: [a] }\n        iat: {",
            "    ClosingClaims:\n", "ClosingClaims.kind: is closed, so an old reader fails on a new value"
        ),
    ])
    func aBrokenRuleIsNamed(_ old: String, _ new: String, _ marker: String, _ fault: String) throws {
        #expect(try faults(old, new, after: marker) == [fault])
    }

    @Test func aClosedEnumerationInAnAnswerFails() throws {
        let faults = try faults(
            "anyOf: [{ type: string, enum: [asks, waitsForMac, done] }, { type: string }]",
            "{ type: string, x-closed: true, enum: [asks, waitsForMac, done] }".trimmingCharacters(in: ["{", "}", " "])
                .replacing(", x-closed: true, enum:", with: "\n          x-closed: true\n          enum:"),
            after: "    Authorization:\n      type: object\n")
        #expect(faults.count == 3)
        #expect(faults.contains("getAuthorization answer.state: is closed, so an old reader fails on a new value"))
    }

    @Test func aSchemaThatHoldsItselfEnds() throws {
        let contract = try Contract(
            yaml: replacing(
                "        name: {",
                with: "        inner: { $ref: \"#/components/schemas/CloneRequest\" }\n        name: {",
                after: "    CloneRequest:\n"))
        #expect(contract.faults == [])
    }

    @Test func somethingElseIsNoDocument() {
        #expect(throws: Contract.NotADocument.self) { try Contract(yaml: "openapi: 3.1.0") }
        #expect(throws: Contract.NotADocument.self) { try Contract(yaml: "paths: { /hello: [] }") }
    }

    // MARK: - Against an older document

    func breaks(_ old: String, _ new: String, after marker: String) throws -> [String] {
        try Contract(yaml: replacing(old, with: new, after: marker)).breaks(from: Contract(yaml: text))
    }

    @Test func whatOasdiffDoesNotReadIsCompared() throws {
        let contract = try Contract(yaml: text)
        #expect(contract.breaks(from: contract) == [])
        #expect(
            try breaks("x-callers: [device, browser]", "x-callers: [device]", after: Self.start)
                == ["startMachine: browser may no longer call it"])
        #expect(
            try breaks("            - noKeptPassword\n", "", after: "    ProblemCode:\n")
                == ["ProblemCode: noKeptPassword is gone"])
        #expect(
            try breaks("      x-repeat: safe\n", "", after: "operationId: takeControl\n")
                == ["takeControl: may no longer be sent twice"])
        #expect(
            try breaks("operationId: startMachine\n", "operationId: bootMachine\n", after: Self.start)
                == ["startMachine: is gone"])
    }

    // oasdiff compares nothing without a path.
    @Test func whatIsSentOutsideAnOperationGetsAPath() throws {
        let paths = try #require(
            (JSONSerialization.jsonObject(with: Contract(yaml: text).comparable()) as? [String: Any])?["paths"]
                as? [String: [String: Any]])
        let sent = paths.filter { $0.key.hasPrefix("/sent/") }.mapValues { Array($0.keys) }
        #expect(
            sent == [
                "/sent/AnswerClaims": ["post"], "/sent/ClosingClaims": ["get"], "/sent/Event": ["get"],
                "/sent/EventKind": ["get"], "/sent/QuestionClaims": ["get"],
            ])
        #expect(paths["/hello"] != nil)
    }

    // Every paired Mac is a device too.
    @Test func openingAnOperationToEveryDeviceKeepsTheMacs() throws {
        #expect(try breaks("x-callers: [mac]", "x-callers: [device]", after: "operationId: receiveMachine\n") == [])
    }

    @Test func aNewMemberOfAQuestionSaysWhetherItWidensAnAllow() throws {
        let needed = "        needed: {"
        #expect(
            try breaks(needed, "        camera: { type: boolean }\n" + needed, after: "    Access:\n")
                .contains(
                    "Question.useMachine.camera: an older app shows the question without it, so x-widens has to say "
                        + "if that matters"))
        #expect(
            try breaks(needed, "        camera: { type: boolean, x-widens: true }\n" + needed, after: "    Access:\n")
                == [])
    }
}
