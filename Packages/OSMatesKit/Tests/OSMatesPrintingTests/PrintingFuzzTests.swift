import Foundation
import OSMatesApplication
import OSMatesTesting
import Testing

@testable import OSMatesPrinting

// What a guest sends the Mac's printer, past the HTTP reader the credential proxy's target covers (ADR-0103, ADR-0293).
enum PrintingFuzzTargets {
    static let all: [FuzzTarget] = [PrinterRequestFuzz.target]
    static let names = all.map(\.name)

    static func named(_ name: String) -> FuzzTarget {
        guard let target = all.first(where: { $0.name == name }) else { fatalError("no fuzz target named \(name)") }
        return target
    }
}

@Suite struct PrintingFuzzTests {
    @Test(
        .timeLimit(.minutes(FuzzCampaign.timeLimitMinutes(of: PrintingFuzzTargets.names))),
        arguments: PrintingFuzzTargets.names)
    func survives(_ name: String) async throws {
        guard let campaign = try FuzzCampaign.make(for: PrintingFuzzTargets.named(name)) else { return }
        let survived = await FuzzCampaign.slots.run {
            await #expect(processExitsWith: .success) { [campaign = campaign as FuzzCampaign] in
                FuzzRunner.run(PrintingFuzzTargets.named(campaign.target), campaign)
            } != nil
        }
        guard survived else {
            let finding = try FuzzRunner.finding(of: campaign)
            Attachment.record(finding.input, named: "\(name)-\(finding.kind.rawValue).bin")
            Attachment.record(finding.standardError, named: "\(name)-stderr.txt")
            Issue.record(Comment(rawValue: finding.issue))
            return
        }
        if campaign.seconds != nil {
            for line in FuzzRunner.summary(of: campaign) { print(line) }
        }
        FuzzRunner.removeWork(of: campaign)
    }

    @Test(.enabled(if: FuzzCampaign.replay != nil)) func replays() throws {
        guard let (name, file) = FuzzCampaign.replay, PrintingFuzzTargets.names.contains(name) else { return }
        try FuzzRunner.replay(PrintingFuzzTargets.named(name), file: file)
    }

    @Test(.enabled(if: FuzzCampaign.writesSeeds)) func writesSeeds() throws {
        for target in PrintingFuzzTargets.all {
            try FuzzCorpus.write(target.seeds, of: target.name)
        }
    }

    @Test func everyTargetHasACorpus() throws {
        for name in PrintingFuzzTargets.names {
            #expect(try !FuzzCorpus.inputs(of: name).isEmpty, "\(name)")
        }
    }

    @Test func everyCorpusHasATarget() throws {
        #expect(FuzzCorpus.suites["PrintingFuzzTests"] == PrintingFuzzTargets.names)
    }
}

// An IPP request in pieces the input picks: none traps or is held past the bound, the pieces change nothing, a message
// reads back as it was written, and its options stay within what the panel is given.
enum PrinterRequestFuzz {
    static let target = FuzzTarget(
        name: "ipp-requests", maximumSize: 16384,
        tokens: [
            "attributes-charset", "utf-8", "printer-uri", "job-name", "media-col", "media-size", "x-dimension",
            "y-dimension", "copies", "sides", "two-sided-long-edge", "document-format", "application/pdf",
        ].map { Array($0.utf8) } + [[0x34, 0, 0, 0, 0], [0x4A, 0, 0], [0x37, 0, 0, 0, 0], [0x21, 0, 0, 0, 4]],
        seeds: seeds
    ) { bytes in
        var input = FuzzInput(bytes)
        let piece = Int(input.integer(UInt16.self)) % 1024 + 1
        let data = input.rest()
        let read = decoded(data, by: piece)
        let whole = decoded(data, by: max(1, data.count))
        precondition(read?.message == whole?.message && read?.rest == whole?.rest, "the pieces changed the request")
        guard let (message, rest) = read else { return }
        precondition(rest.count < data.count, "more followed than came")
        let written = message.encoded()
        if written.count <= IPPDecoder.maximumBytes {
            precondition(decoded(written, by: written.count)?.message == message, "the request reads back differently")
        }
        for group in message.groups {
            let options = PrintOptions(group.attributes)
            precondition((1...PrinterDescription.maximumCopies).contains(Int32(options.copies)))
            if let paper = options.paper {
                precondition((1000...200_000).contains(paper.width) && (1000...200_000).contains(paper.height))
            }
            for attribute in group.attributes {
                for value in attribute.values {
                    _ = MacPrinter.shown(value.string ?? "")
                }
            }
        }
    }

    private static func decoded(_ data: [UInt8], by piece: Int) -> (message: IPPMessage, rest: [UInt8])? {
        var decoder = IPPDecoder()
        var offset = 0
        do {
            while offset < data.count {
                let end = min(offset + piece, data.count)
                let read = try decoder.feed(data[offset..<end])
                offset = end
                if let (message, rest) = read { return (message, rest + data[offset...]) }
            }
        } catch {
            return nil
        }
        return nil
    }

    static var seeds: [FuzzSeed] {
        func program(_ piece: UInt16, _ message: IPPMessage, _ document: [UInt8] = []) -> [UInt8] {
            var program = FuzzProgram()
            program.integer(piece)
            program.rest(message.encoded() + document)
            return program.bytes
        }
        let operation = IPPGroup(
            IPPGroup.operation,
            [
                IPPAttribute("attributes-charset", .charset("utf-8")),
                IPPAttribute("job-name", .name("Invoice")), IPPAttribute("last-document", .boolean(true)),
            ])
        let size = IPPValue.collection([
            IPPAttribute("x-dimension", .integer(20999)), IPPAttribute("y-dimension", .integer(29699)),
        ])
        let job = IPPGroup(
            IPPGroup.job,
            [
                IPPAttribute("copies", .integer(2)), IPPAttribute("sides", .keyword("two-sided-long-edge")),
                IPPAttribute("media-col", .collection([IPPAttribute("media-size", size)])),
                IPPAttribute("printer-resolution", .resolution(600)),
            ])
        return [
            FuzzSeed(
                "print-job",
                program(
                    7, IPPMessage(major: 2, minor: 0, code: 2, requestID: 1, groups: [operation, job]),
                    Array("%PDF-1.7".utf8))),
            FuzzSeed(
                "get-printer-attributes",
                program(1023, IPPMessage(major: 1, minor: 1, code: 11, requestID: 9, groups: [operation]))),
        ]
    }
}
