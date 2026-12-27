import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Synchronization

@testable import OSMatesPrinting

// A guest at the printer: each call is one connection with one request, as Windows' driver makes them.
struct GuestSide {
    let printer: MacPrinter
    let desk: FakePrintDesk
    let folder: URL
    let reports = Reports()

    final class Reports: Sendable {
        private let all = Mutex<[GuestPrintReport]>([])
        var list: [GuestPrintReport] { all.withLock { $0 } }
        func add(_ report: GuestPrintReport) { all.withLock { $0.append(report) } }
    }

    init(
        desk: FakePrintDesk = FakePrintDesk(), timing: MacPrinter.Timing = MacPrinter.Timing(),
        freeSpace: @escaping @Sendable () -> Int64? = { 1 << 40 }
    ) {
        self.desk = desk
        folder = FileManager.default.temporaryDirectory.appending(path: "osmates-printing-\(UUID().uuidString)")
        let reports = reports
        printer = MacPrinter(
            folder: folder, desk: desk, timing: timing, freeSpace: freeSpace, report: { reports.add($0) })
    }

    static let pdf = Array("%PDF-1.7\n%%EOF\n".utf8)

    static func request(
        _ operation: IPPOperation, _ attributes: [IPPAttribute] = [], job: [IPPAttribute]? = nil, major: UInt8 = 2
    ) -> IPPMessage {
        let base = [
            IPPAttribute("attributes-charset", .charset("utf-8")),
            IPPAttribute("attributes-natural-language", .language("en-us")),
            IPPAttribute("printer-uri", .uri(PrinterDescription.uri)),
            IPPAttribute("requesting-user-name", .name("PC\\person")),
        ]
        return IPPMessage(
            major: major, minor: 0, code: operation.rawValue, requestID: 7,
            groups: [IPPGroup(IPPGroup.operation, base + attributes)]
                + (job.map { [IPPGroup(IPPGroup.job, $0)] } ?? []))
    }

    static func http(
        _ body: [UInt8], method: String = "POST", target: String = "/ipp/print", host: String = "127.79.83.53:631",
        type: String = "application/ipp", extra: String = ""
    ) -> Data {
        let head =
            "\(method) \(target) HTTP/1.1\r\nHost: \(host)\r\nContent-Type: \(type)\r\n"
            + "Content-Length: \(body.count)\r\nConnection: Close\r\n\(extra)\r\n"
        return Data(head.utf8) + Data(body)
    }

    // What the printer sends back to `bytes`, whole.
    func exchange(_ bytes: Data) async throws -> (head: String, body: [UInt8]) {
        let pair = FakeConnectionPair()
        try pair.client.write(bytes)
        async let served: Void = printer.serve(pair.forward)
        let answer = try await pair.client.readAll()
        pair.client.finish()
        await served
        let end = answer.firstRange(of: Data("\r\n\r\n".utf8)) ?? answer.endIndex..<answer.endIndex
        return (String(decoding: answer[..<end.lowerBound], as: UTF8.self), Array(answer[end.upperBound...]))
    }

    func send(_ message: IPPMessage, document: [UInt8] = []) async throws -> IPPMessage {
        let (_, body) = try await exchange(Self.http(message.encoded() + document))
        var decoder = IPPDecoder()
        guard let (answer, _) = try decoder.feed(body[...]) else { throw TestFailure(description: "not an IPP answer") }
        return answer
    }

    // Create-Job, then Send-Document, as Windows prints.
    func submit(_ name: String = "Invoice", _ template: [IPPAttribute] = [], document: [UInt8] = pdf) async throws
        -> Int32
    {
        let created = try await send(Self.request(.createJob, [IPPAttribute("job-name", .name(name))], job: template))
        guard let id = created.first(IPPGroup.job)?["job-id"]?.values.first?.number else {
            throw TestFailure(description: "no job: \(created.code)")
        }
        _ = try await send(Self.document(of: id), document: document)
        return id
    }

    static func document(of id: Int32) -> IPPMessage {
        request(
            .sendDocument,
            [
                IPPAttribute("job-id", .integer(id)), IPPAttribute("document-format", .mimeType("application/pdf")),
                IPPAttribute("last-document", .boolean(true)),
            ])
    }

    func state(of id: Int32) async throws -> (state: Int32?, reason: String?, status: UInt16) {
        let answer = try await send(Self.request(.getJobAttributes, [IPPAttribute("job-id", .integer(id))]))
        let job = answer.first(IPPGroup.job)
        return (job?["job-state"]?.values.first?.number, job?["job-state-reasons"]?.values.first?.string, answer.code)
    }

    var spooled: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
    }
}
