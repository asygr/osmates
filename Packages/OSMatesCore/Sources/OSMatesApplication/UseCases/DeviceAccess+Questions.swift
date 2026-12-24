import Foundation
import OSMatesDomain

// Agents' questions on the person's devices: what each is sent, and the one path of an answer, whether it came over the
// network or through iCloud (docs/remote-protocol.md section 9).
extension DeviceAccess {
    // A question came, changed or ended.
    public nonisolated func questionsChanged() {
        Task {
            await followQuestions()
            cloudCopiesChanged()
        }
    }

    func followQuestions() async {
        guard let agents else { return }
        let asked = await agents.askedQuestions()
        questionsChanged(ledger.follow(asked.questions, at: asked.sequence, now: now()))
    }

    // A browser gets nothing that is signed.
    private func signing(for device: RemoteDeviceID) throws -> MacRemoteKeys {
        if device.isPasskey { return try macKeys() }
        guard let keys = listener?.keys else { throw DeviceRefusalReason.turnedOff }
        return keys
    }

    // iCloud and a browser need none of the devices' listener, so their questions go on without one.
    func macKeys() throws -> MacRemoteKeys {
        if let keys = listener?.keys ?? keptKeys { return keys }
        let keys = try keyStore.macRemoteKeys()
        keptKeys = keys
        return keys
    }

    func questions(for device: RemoteDeviceID) async throws -> [RemoteQuestionEntry] {
        await followQuestions()
        guard isPaired(device) else { throw DeviceRefusalReason.notPaired }
        return try ledger.list(for: device, signedBy: signing(for: device).signing)
    }

    func question(_ id: String, for device: RemoteDeviceID) async throws -> RemoteQuestionEntry {
        await followQuestions()
        guard isPaired(device) else { throw DeviceRefusalReason.notPaired }
        guard let entry = try ledger.entry(id, for: device, signedBy: signing(for: device).signing) else {
            throw DeviceRefusalReason.noSuchQuestion
        }
        return entry
    }

    // MARK: - Answers

    func answerQuestion(
        _ id: String, with token: String, by way: RemoteAnswerWay, run: UUID
    ) async throws -> RemoteQuestionEntry {
        guard let request = running[run], !request.isSpent,
            request.operation == (way == .confirmed ? "confirmAnswer" : "answerQuestion")
        else { throw DeviceRefusalReason.notAdmitted }
        running[run]?.isSpent = true
        let answered = try await take(by: way) {
            try self.judge(token, by: way, from: request.device.id, to: id)
        }
        return try await question(answered, for: request.device.id)
    }

    // One JWE of iCloud's. False when it is for another Mac of the person's. Throws when it can't be decided now, so
    // that it is read again later.
    public func answerFromCloud(_ token: String) async throws -> Bool {
        let keys = try macKeys()
        guard (try? CompactJWE.keyID(of: token)) == JWK(keys.sealing.publicKey).thumbprint else { return false }
        // The person lets no device answer.
        guard isOn else { return true }
        do {
            _ = try await take(by: .cloud) { try self.judge(token, by: .cloud, from: nil, to: nil) }
        } catch is QuestionLedger.Refusal {}
        return true
    }

    // Gives the question that `judge` says was answered.
    func take(by way: RemoteAnswerWay, _ judge: () throws -> QuestionLedger.Verdict) async throws -> String {
        guard let agents else { throw QuestionLedger.Refusal.noSuchQuestion }
        // A second look says who was first, or that the question has other words by now.
        for _ in 0..<2 {
            await followQuestions()
            let verdict = try judge()
            guard case .take(let answer) = verdict else {
                guard case .taken(let id) = verdict else { break }
                return id
            }
            let ticket = try await record(answer, by: way)
            // The device may have been removed while the line was written.
            guard (try? judge()) == verdict else {
                await audit.end(ticket, AuditOutcome(.refused, error: "changed"), detail: [:])
                continue
            }
            do {
                try await agents.answer(
                    answer.approval.id, with: answer.approval.answer(answer.decision), by: answer.device,
                    digest: answer.digest)
            } catch {
                await audit.end(ticket, AuditOutcome(.refused, error: "changed"), detail: [:])
                continue
            }
            await audit.end(ticket, .ok, detail: [:])
            await followQuestions()
            return answer.question
        }
        throw DeviceRefusalReason.notKept
    }

    private func judge(
        _ token: String, by way: RemoteAnswerWay, from caller: RemoteDeviceID?, to question: String?
    ) throws -> QuestionLedger.Verdict {
        let verdict = try ledger.judge(
            token, by: way, from: caller, devices: book().devices, keys: macKeys(), now: now())
        let answered =
            switch verdict {
            case .take(let answer): answer.question
            case .taken(let id): id
            }
        guard question == nil || question == answered else { throw QuestionLedger.Refusal.badToken }
        return verdict
    }

    private func record(_ answer: QuestionLedger.Answer, by way: RemoteAnswerWay) async throws -> AuditTicket? {
        var detail = AuditDetail.answer(answer.approval.id, answer.approval.answer(answer.decision))
        detail["way"] = AuditValue(way == .cloud ? "icloud" : answer.device.id.isPasskey ? "web" : "api")
        detail["confirmed"] = AuditValue(answer.isConfirmed)
        var machine: AuditMachine?
        if case .machine(let id) = answer.approval.subject.target { machine = AuditMachine(id: id) }
        do {
            return try await audit.begin(
                AuditCall(op: "answerApproval", machine: machine, detail: detail, mustBeWritten: true),
                by: AuditActor(device: answer.device), tool: nil)
        } catch {
            throw DeviceRefusalReason.auditUnavailable
        }
    }

    // MARK: - iCloud

    func notifications(of device: PairedDevice) -> DeviceNotifications {
        guard let account = device.cloudAccount else { return .off }
        guard device.keys.sealing != nil else { return .noSealingKey }
        guard !account.isEmpty else { return .noAccount }
        switch cloudAccount {
        case .unavailable: return .macUnavailable
        case .signedOut: return .macSignedOut
        case .signedIn(let own) where own != account: return .otherAccount
        case .signedIn: break
        }
        return switch cloudFailure {
        case .unreachable: .macUnavailable
        case .dataDeleted: .dataDeleted
        case nil: .on
        }
    }

    // The account this Mac writes to, as iCloud says.
    public func cloudAccount(is account: CloudAccount) {
        cloudAccount = account
    }

    // Nil once copies and answers get through again.
    public func cloudFailed(_ failure: CloudFailure?) {
        cloudFailure = failure
    }

    private func readsCloud(_ device: PairedDevice) -> Bool {
        guard case .signedIn(let own) = cloudAccount else { return false }
        return device.keys.sealing != nil && device.cloudAccount == own
    }

    // Every question as iCloud should have it, and the end of each of `written` that no agent waits for any more. While
    // This Network is off nobody reads a question that waits, but the end of one still goes out.
    public func cloudCopies(closing written: [String]) async throws -> [CloudCopy] {
        await followQuestions()
        let devices = try book().devices
        // No keys are made for a Mac that has no devices.
        guard !devices.isEmpty || !written.isEmpty else { return [] }
        let key = try macKeys().signing
        let readers = devices.filter(readsCloud)
        var copies = try ledger.copies(for: readers, signedBy: key)
        let known = Set(copies.map(\.question))
        copies += try written.filter { !known.contains($0) }.map {
            try QuestionLedger.withdrawn($0, at: now(), for: readers, signedBy: key)
        }
        guard !isOn else { return copies }
        return copies.map { copy in
            guard copy.kind == .question else { return copy }
            var gone = copy
            gone.readers = []
            return gone
        }
    }
}
