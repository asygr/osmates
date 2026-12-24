import Crypto
import Foundation
import HTTPTypes
import OSMatesApplication
import OSMatesDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime

// What every operation passes before it runs, by its rule in the document: who may call it, how much it reads, and for
// a paired device or a signed-in browser osmatesd's word on its key, its confirmation and the trail
// (docs/remote-protocol.md sections 3, 7, 8, 11 and 13).
struct RemoteCallMiddleware: ServerMiddleware {
    typealias Next =
        @Sendable (HTTPRequest, HTTPBody?, ServerRequestMetadata) async throws -> (HTTPResponse, HTTPBody?)

    // An answer that is kept for its Idempotency-Key.
    private static let longestAnswer = 1 << 20

    let rules: [String: OperationRule]
    let service: any DeviceCallService
    let rates: RemoteRequestRates

    func intercept(
        _ request: HTTPRequest, body: HTTPBody?, metadata: ServerRequestMetadata, operationID: String, next: Next
    ) async throws -> (HTTPResponse, HTTPBody?) {
        guard let rule = rules[operationID] else {
            throw ProblemError(500, .internalError, "\(operationID) has no rule.")
        }
        let caller = RemoteCaller.current
        if let caller, !caller.reaches(rule) {
            if caller.isBrowser, caller.session == nil { throw BrowserServices.signInNeeded }
            throw Self.notAllowed
        }
        guard let caller, let device = caller.id else {
            guard rule.allows(.anyone) else {
                guard caller?.isBrowser != true else { throw BrowserServices.signInNeeded }
                throw ProblemError(401, .deviceNotPaired, "This Mac isn't paired with the device.")
            }
            return try await next(request, Self.read(request, body, operationID).body, metadata)
        }
        // A long wait is no work, and each answer to one brings the next.
        let waits = request.method == .get && request.path?.contains(#/[?&]wait=/#) ?? false
        guard waits || rates.enter(device) else {
            throw ProblemError(
                429, .tooManyRequests, "The Mac still works on 16 requests of this caller.",
                fields: [(.retryAfter, "1")])
        }
        defer { if !waits { rates.leave(device) } }

        let call = Call(
            rule: rule, caller: caller, id: operationID,
            asked: DeviceRequest(
                device: device, session: caller.session?.id, address: caller.address, operation: operationID,
                method: request.method.rawValue, target: request.path ?? "",
                machine: metadata.pathParameters["machineId"].map(String.init), isAudited: rule.isAudited))
        let ready: (request: DeviceRequest, body: HTTPBody?)
        do {
            ready = try await prepared(call, request, body)
            // Pairing is recorded by what comes of it, and needs none of the rest.
            if rule.allows(.anyone) { return try await next(request, ready.body, metadata) }
        } catch {
            let problem = ProblemError(answering: error)
            _ = try? await service.answer(.refused(call.asked, code: problem.code.rawValue))
            throw problem
        }
        guard ready.request.isAudited || ready.request.needsConfirmation || ready.request.key != nil else {
            return try await next(request, ready.body, metadata)
        }
        return try await admitted(ready.request, request, hasBody: ready.request.bodyDigest != nil) {
            try await next(request, ready.body, metadata)
        }
    }

    private static let notAllowed = ProblemError(404, .callerNotAllowed, "This device can't do that.")

    private struct Call {
        var rule: OperationRule
        var caller: RemoteCaller
        var id: String
        var asked: DeviceRequest
    }

    private func prepared(
        _ call: Call, _ request: HTTPRequest, _ body: HTTPBody?
    ) async throws -> (request: DeviceRequest, body: HTTPBody?) {
        guard call.rule.allows(call.caller.kind) else {
            throw Self.notAllowed
        }
        let isToken = try AnswerToken.isToken(
            request.headerFields[.contentType], for: call.id, by: call.caller.kind)
        let read = try await Self.read(request, body, call.id)
        var asked = call.asked
        asked.bodyDigest = read.data.map { Data(SHA256.hash(data: $0)) }
        asked.key = call.rule.needsKey(request.method) ? try IdempotencyKey.text(of: request) : nil
        asked.needsConfirmation = call.rule.risk == .confirm && !isToken
        if asked.needsConfirmation, let proof = try? ConfirmationSignature.proof(of: request, body: read.data) {
            asked.signature = DeviceSignature(
                nonce: proof.nonce, keyID: proof.keyID, macID: proof.macID, signed: proof.signed,
                signature: proof.signature)
        }
        return (asked, read.body)
    }

    // No data without a body, and for an upload, whose body is a stream.
    private static func read(
        _ request: HTTPRequest, _ body: HTTPBody?, _ operationID: String
    ) async throws -> (data: Data?, body: HTTPBody?) {
        guard let body else { return (nil, nil) }
        guard let limit = BodyLimit.longest(of: request.headerFields[.contentType], for: operationID) else {
            RemoteAPI.channel?.triggerUserOutboundEvent(RemoteConnectionHandler.BodyIsStream(), promise: nil)
            return (nil, body)
        }
        let data = try await BodyLimit.collect(body, upTo: limit)
        // The server gives a request without a body an empty one, and the client signs no digest for it.
        return data.isEmpty ? (nil, nil) : (data, HTTPBody(data))
    }

    private func admitted(
        _ asked: DeviceRequest, _ request: HTTPRequest, hasBody: Bool,
        _ work: @Sendable () async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        guard case .admission(let admission) = try await service.answer(.begin(asked)) else {
            throw ProblemError(500, .internalError, "Something went wrong on this Mac.")
        }
        switch admission {
        case .again(let answer): return Self.response(answer)
        case .refused(let reason): throw ProblemError(reason)
        case .confirm(let nonce, let keyID, let macID):
            let challenge = try ConfirmationSignature.challenge(
                for: request, hasBody: hasBody, keyID: keyID, nonce: nonce, macID: macID)
            throw ProblemError(
                401, .confirmationRequired, "Confirm that it's you.", fields: [(.acceptSignature, challenge)])
        case .confirmWithPasskey(let asked): throw try PasskeySignIn.confirmation(asked)
        case .run(let id):
            return try await RemoteCaller.$run.withValue(id) { try await run(id, isKept: asked.key != nil, work) }
        }
    }

    private func run(
        _ id: UUID, isKept: Bool, _ work: @Sendable () async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let response: HTTPResponse
        let body: HTTPBody?
        do {
            (response, body) = try await work()
        } catch {
            let problem = ProblemError(answering: error)
            await end(id, .refused(code: problem.code.rawValue))
            throw error
        }
        let status = response.status.code
        guard isKept else {
            await end(id, .answered(status: status, nil))
            return (response, body)
        }
        do {
            let data = if let body { try await Data(collecting: body, upTo: Self.longestAnswer) } else { Data() }
            let answer = DeviceAnswer(
                status: status, fields: response.headerFields.map { .init(name: $0.name.rawName, value: $0.value) },
                body: data)
            await end(id, .answered(status: status, answer))
            return Self.response(answer)
        } catch {
            await end(id, .answered(status: status, nil))
            throw error
        }
    }

    // Told also when the client left, which cancels a read.
    private func end(_ id: UUID, _ end: DeviceRequestEnd) async {
        await Task { [service] in _ = try? await service.answer(.end(id, end)) }.value
    }

    private static func response(_ answer: DeviceAnswer) -> (HTTPResponse, HTTPBody?) {
        var response = HTTPResponse(status: .init(code: answer.status))
        for field in answer.fields {
            guard let name = HTTPField.Name(field.name) else { continue }
            response.headerFields.append(HTTPField(name: name, value: field.value))
        }
        return (response, answer.body.isEmpty ? nil : HTTPBody(answer.body))
    }
}

extension ProblemError {
    // osmatesd's refusal in the contract's words.
    init(_ reason: DeviceRefusalReason) {
        switch reason {
        case .notPaired: self.init(401, .deviceNotPaired, "This Mac isn't paired with the device.")
        case .turnedOff: self.init(409, .turnedOff, "Remote access is off on this Mac.")
        case .confirmationImpossible:
            self.init(409, .confirmationInvalid, "This device has no passcode to confirm with.")
        case .ticketExpired: self = PasskeySignIn.ticketExpired
        case .passkeyInvalid(let problem): self.init(passkey: problem)
        case .keyReused: self.init(422, .idempotencyKeyReused, "This Idempotency-Key was for another request.")
        case .keyInUse: self.init(409, .idempotencyKeyInUse, "This request is still under way.")
        case .outcomeUnknown:
            self.init(500, .internalError, "OSMates ended during this request. Look whether it was done.")
        case .auditUnavailable:
            self.init(503, .auditUnavailable, "The Mac can't write its audit trail.", fields: [(.retryAfter, "5")])
        case .notKept: self.init(500, .internalError, "The Mac can't keep the request, so it wasn't done.")
        case .notAdmitted: self.init(500, .internalError, "OSMates ended during this request, so it wasn't done.")
        case .pairingClosed: self.init(409, .pairingClosed, "Open Settings > Remote > Add on the Mac first.")
        case .pairingSecretWrong: self.init(409, .pairingSecretWrong, "This code is for another pairing.")
        case .pairingBusy: self.init(409, .pairingBusy, "Another device is asking.")
        case .commitmentBroken: self.init(409, .commitmentBroken, "The pairing was changed on the way.")
        case .noSuchPairing: self.init(404, .noSuchPairing, "This pairing is over.")
        case .deviceKeyTaken: self.init(409, .keyInUse, "Another device has one of these keys.")
        case .notAnIPhone: self.init(409, .notAnIPhone, "Only an iPhone adds an Apple Watch.")
        case .unreadable: self.init(400, .invalidRequest, "The request can't be read.")
        case .noSuchQuestion: self.init(404, .noSuchQuestion, "The Mac no longer has this question.")
        case .questionClosed(let closing):
            self.init(409, .questionClosed, "The question was closed already.")
            self.closing = try? .init(closing)
        case .questionExpired: self.init(410, .questionExpired, "The question ran out.")
        case .questionChanged: self.init(409, .questionChanged, "The answer is to other words than the Mac sent.")
        case .notOffered: self.init(409, .notOffered, "The question doesn't offer this answer.")
        case .badToken: self.init(400, .badToken, "The answer can't be read.")
        case .tooSoon(let seconds):
            self.init(
                429, .tooManyRequests, "The person at the Mac said no.", fields: [(.retryAfter, String(seconds))])
        }
    }
}
