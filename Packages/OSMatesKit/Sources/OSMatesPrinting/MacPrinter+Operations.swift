import Foundation
import OSMatesApplication
import OSMatesDomain

// The operations of RFC 8011 4 on the printer's jobs.
extension MacPrinter {
    enum Step: Sendable {
        case answer(IPPMessage)
        // The request goes on with the document of this job.
        case document(Int32)
    }

    func begin(_ request: IPPMessage) -> Step {
        do {
            let operation = try Self.checked(request)
            let attributes = request.first(IPPGroup.operation) ?? IPPGroup(IPPGroup.operation, [])
            let template = request.first(IPPGroup.job)?.attributes ?? []
            switch operation {
            case .getPrinterAttributes: return .answer(try describe(attributes, to: request))
            case .validateJob:
                let options = try Self.options(template, attributes)
                try checkRoom()
                return .answer(Self.answer(to: request, options.unsupported))
            case .createJob:
                let options = try Self.options(template, attributes)
                let job = try create(named: Self.name(attributes), by: Self.user(attributes), options)
                return .answer(accepted(job, request))
            case .printJob:
                let options = try Self.options(template, attributes)
                let job = try create(named: Self.name(attributes), by: Self.user(attributes), options)
                try startDocument(of: job.id)
                return .document(job.id)
            case .sendDocument:
                let job = try target(attributes)
                try Self.checkDocument(attributes)
                guard attributes["last-document"]?.values.first?.flag != nil else { throw IPPStatus.badRequest }
                try startDocument(of: job.id)
                return .document(job.id)
            case .cancelJob:
                try withdraw(try target(attributes).id)
                return .answer(Self.answer(to: request))
            case .closeJob:
                return .answer(try close(try target(attributes), request))
            case .cancelMyJobs:
                let user = Self.user(attributes)
                for job in openJobs where job.user == user { try? withdraw(job.id) }
                return .answer(Self.answer(to: request))
            case .getJobAttributes:
                let names = Self.requested(attributes) ?? ["all"]
                return .answer(Self.answer(to: request, groups: [group(try target(attributes), names)]))
            case .getJobs:
                return .answer(try list(attributes, to: request))
            }
        } catch {
            return .answer(Self.refusal(of: request, error as? IPPStatus ?? .internalError))
        }
    }

    // Nil while the document is taken.
    func take(_ bytes: [UInt8], for id: Int32, of request: IPPMessage) -> IPPMessage? {
        do {
            try append(bytes, to: id)
            return nil
        } catch {
            return Self.refusal(of: request, error)
        }
    }

    func finish(_ id: Int32, _ request: IPPMessage) -> IPPMessage {
        do {
            try endDocument(of: id)
            guard let job = job(id) else { throw IPPStatus.notFound }
            return accepted(job, request)
        } catch {
            return Self.refusal(of: request, error as? IPPStatus ?? .internalError)
        }
    }

    // MARK: - Requests

    // What RFC 8011 4.1 asks of every request, before anything of it is used.
    private static func checked(_ request: IPPMessage) throws(IPPStatus) -> IPPOperation {
        guard request.major == 1 || request.major == 2 else { throw .versionNotSupported }
        guard request.requestID > 0, request.groups.first?.tag == IPPGroup.operation,
            request.groups.filter({ $0.tag == IPPGroup.operation }).count == 1, let first = request.groups.first,
            first.attributes.count >= 2, first.attributes[0].name == "attributes-charset",
            first.attributes[1].name == "attributes-natural-language",
            request.groups.allSatisfy({ Set($0.attributes.map(\.name)).count == $0.attributes.count })
        else { throw .badRequest }
        guard let charset = first.attributes[0].values.first?.string?.lowercased(),
            charset == "utf-8" || charset == "us-ascii"
        else { throw .charsetNotSupported }
        guard let operation = IPPOperation(rawValue: request.code) else { throw .operationNotSupported }
        guard first["printer-uri"] != nil || (operation.isAboutOneJob && first["job-uri"] != nil) else {
            throw .badRequest
        }
        return operation
    }

    private static func options(_ template: [IPPAttribute], _ operation: IPPGroup) throws(IPPStatus) -> PrintOptions {
        try checkDocument(operation)
        let options = PrintOptions(template)
        if operation["ipp-attribute-fidelity"]?.values.first?.flag == true, !options.unsupported.isEmpty {
            throw .notSupportedHere
        }
        return options
    }

    private static func checkDocument(_ operation: IPPGroup) throws(IPPStatus) {
        if let format = operation["document-format"]?.values.first?.string?.lowercased() {
            guard format == PrinterDescription.format || format == "application/octet-stream" else {
                throw .formatNotSupported
            }
        }
        if let compression = operation["compression"]?.values.first?.string, compression != "none" {
            throw .compressionNotSupported
        }
    }

    private static func name(_ operation: IPPGroup) -> String {
        operation["job-name"]?.values.first?.string ?? ""
    }

    private static func user(_ operation: IPPGroup) -> String {
        operation["requesting-user-name"]?.values.first?.string ?? "anonymous"
    }

    private static func requested(_ operation: IPPGroup) -> Set<String>? {
        operation["requested-attributes"].map { Set($0.values.compactMap(\.string)) }
    }

    private func target(_ operation: IPPGroup) throws(IPPStatus) -> Job {
        let id: Int32?
        if let uri = operation["job-uri"]?.values.first?.string {
            id = uri.split(separator: "/").last.flatMap { Int32($0) }
        } else {
            id = operation["job-id"]?.values.first?.number
        }
        guard let id else { throw .badRequest }
        guard let job = job(id) else { throw .notFound }
        return job
    }

    // A job closed before its document came has nothing to print.
    private func close(_ job: Job, _ request: IPPMessage) throws(IPPStatus) -> IPPMessage {
        switch job.stage {
        case .announced: try withdraw(job.id)
        case .receiving, .waiting: break
        case .settled: throw .notPossible
        }
        return Self.answer(to: request)
    }

    // MARK: - Answers

    private static func answer(
        to request: IPPMessage, _ unsupported: [IPPAttribute] = [], status: IPPStatus = .ok, groups: [IPPGroup] = []
    ) -> IPPMessage {
        let operation = IPPGroup(
            IPPGroup.operation,
            [
                IPPAttribute("attributes-charset", .charset("utf-8")),
                IPPAttribute("attributes-natural-language", .language("en")),
            ])
        let named = unsupported.isEmpty ? [] : [IPPGroup(IPPGroup.unsupported, unsupported)]
        let code = status == .ok && !unsupported.isEmpty ? IPPStatus.okIgnored : status
        return IPPMessage(
            major: request.major == 1 ? 1 : 2, minor: request.major == 1 ? 1 : 0, code: code.rawValue,
            requestID: request.requestID, groups: [operation] + named + groups)
    }

    private static func refusal(of request: IPPMessage, _ status: IPPStatus) -> IPPMessage {
        guard status == .notSupportedHere else { return answer(to: request, status: status) }
        let unsupported = PrintOptions(request.first(IPPGroup.job)?.attributes ?? []).unsupported
        return answer(to: request, unsupported, status: status)
    }

    private func accepted(_ job: Job, _ request: IPPMessage) -> IPPMessage {
        let names: Set = ["job-uri", "job-id", "job-state", "job-state-reasons"]
        return Self.answer(to: request, job.options.unsupported, groups: [group(job, names)])
    }

    private func describe(_ operation: IPPGroup, to request: IPPMessage) throws(IPPStatus) -> IPPMessage {
        try Self.checkDocument(operation)
        let state = PrinterDescription.State(
            uptime: uptime, date: Self.dateTime(timing.date()), queued: Int32(openJobs.count))
        let names = Self.requested(operation) ?? ["all"]
        let attributes = PrinterDescription.attributes(state).filter { attribute in
            if names.contains(attribute.name) { return true }
            // PWG 5100.7 6.9.19: it comes only when it is asked for by name.
            guard attribute.name != "media-col-database" else { return false }
            let isTemplate = PrintOptions.names.contains { attribute.name.hasPrefix($0 + "-") }
            return names.contains("all") || names.contains(isTemplate ? "job-template" : "printer-description")
        }
        return Self.answer(to: request, groups: [IPPGroup(IPPGroup.printer, attributes)])
    }

    private func list(_ operation: IPPGroup, to request: IPPMessage) throws(IPPStatus) -> IPPMessage {
        let wanted: [Job]
        switch operation["which-jobs"]?.values.first?.string ?? "not-completed" {
        case "not-completed": wanted = openJobs
        // The newest first (RFC 8011 4.2.6.2).
        case "completed": wanted = jobs.filter(\.isSettled).reversed()
        default: throw .notSupportedHere
        }
        let isMine = operation["my-jobs"]?.values.first?.flag == true
        let user = Self.user(operation)
        let limit = operation["limit"]?.values.first?.number.map { Int(max(1, $0)) } ?? .max
        let names = Self.requested(operation) ?? ["job-uri", "job-id"]
        let groups = wanted.filter { !isMine || $0.user == user }.prefix(limit).map { group($0, names) }
        return Self.answer(to: request, groups: groups)
    }

    private func group(_ job: Job, _ names: Set<String>) -> IPPGroup {
        let state = Self.state(of: job)
        let settledAt = job.settledAt.map { IPPValue.integer($0) } ?? .notYet
        let all = [
            IPPAttribute("job-uri", .uri("\(PrinterDescription.uri)/\(job.id)")),
            IPPAttribute("job-id", .integer(job.id)),
            IPPAttribute("job-printer-uri", .uri(PrinterDescription.uri)),
            IPPAttribute("job-name", .name(job.name)),
            IPPAttribute("job-originating-user-name", .name(job.user)),
            IPPAttribute("job-state", .enumeration(state.number)),
            IPPAttribute("job-state-reasons", .keyword(state.reason)),
            IPPAttribute("job-state-message", .text(state.message)),
            IPPAttribute("job-printer-up-time", .integer(uptime)),
            IPPAttribute("time-at-creation", .integer(job.createdAt)),
            IPPAttribute("time-at-processing", settledAt),
            IPPAttribute("time-at-completed", settledAt),
        ]
        let isWhole = names.contains("all") || names.contains("job-description")
        return IPPGroup(IPPGroup.job, all.filter { isWhole || names.contains($0.name) })
    }

    // RFC 8011 5.3.7: a job is held while it waits for the person, and completed once the Mac's print system has it.
    private static func state(of job: Job) -> (number: Int32, reason: String, message: String) {
        switch job.stage {
        case .announced, .receiving: (4, "job-incoming", "")
        case .waiting where job.isWithdrawing: (4, "processing-to-stop-point", "")
        case .waiting: (4, "job-hold-until-specified", "Waits for the print panel on the Mac.")
        case .settled(.printed), .settled(.saved): (9, "job-completed-successfully", "")
        case .settled(.cancelled): (7, "job-canceled-at-device", "Cancelled on the Mac.")
        case .settled(.withdrawn): (7, "job-canceled-by-user", "")
        case .settled(.failed): (8, "aborted-by-system", "")
        }
    }

    // RFC 2579's DateAndTime, in UTC.
    private static func dateTime(_ date: Date) -> [UInt8] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = parts.year ?? 0
        let rest = [parts.month, parts.day, parts.hour, parts.minute, parts.second].map {
            UInt8(truncatingIfNeeded: $0 ?? 0)
        }
        return [UInt8(truncatingIfNeeded: year >> 8), UInt8(truncatingIfNeeded: year)] + rest
            + [0, UInt8(ascii: "+"), 0, 0]
    }
}
