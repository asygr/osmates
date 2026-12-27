import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Testing

@testable import OSMatesPrinting

@Suite(.timeLimit(.minutes(2))) struct MacPrinterTests {
    @Test func describesItselfAsAskedFor() async throws {
        let guest = GuestSide()
        let all = try await guest.send(GuestSide.request(.getPrinterAttributes))
        let printer = try #require(all.first(IPPGroup.printer))
        #expect(all.code == IPPStatus.ok.rawValue)
        #expect(all.requestID == 7)
        #expect(printer["document-format-supported"]?.values == [.mimeType("application/pdf")])
        #expect(printer["printer-uuid"]?.values.first?.string == "urn:uuid:\(GuestPrinterAddress.uuid)")
        #expect(printer["ipp-features-supported"] == nil)
        #expect(printer["media-col-database"] == nil)

        let asked = IPPAttribute("requested-attributes", [.keyword("media-col-database"), .keyword("printer-name")])
        let some = try await guest.send(GuestSide.request(.getPrinterAttributes, [asked]))
        #expect(some.first(IPPGroup.printer)?.attributes.map(\.name) == ["printer-name", "media-col-database"])

        let template = IPPAttribute("requested-attributes", .keyword("job-template"))
        let jobs = try await guest.send(GuestSide.request(.getPrinterAttributes, [template]))
        #expect(jobs.first(IPPGroup.printer)?["sides-supported"] != nil)
        #expect(jobs.first(IPPGroup.printer)?["printer-name"] == nil)
    }

    // The request Windows 11 26H2 sent for two copies on both sides in grey.
    @Test func asksThePersonAndCompletesOnceTheMacHasIt() async throws {
        let guest = GuestSide()
        let template = [
            IPPAttribute("copies", .integer(2)),
            IPPAttribute(
                "media-col",
                .collection([
                    IPPAttribute(
                        "media-size",
                        .collection([
                            IPPAttribute("x-dimension", .integer(20999)), IPPAttribute("y-dimension", .integer(29699)),
                        ])), IPPAttribute("media-type", .keyword("stationery")),
                ])),
            IPPAttribute("output-bin", .keyword("face-down")),
            IPPAttribute("print-color-mode", .keyword("monochrome")),
            IPPAttribute("print-quality", .enumeration(4)),
            IPPAttribute("sides", .keyword("two-sided-long-edge")),
            IPPAttribute("orientation-requested", .enumeration(3)),
            IPPAttribute("printer-resolution", .resolution(600)),
        ]
        let id = try await guest.submit("Invoice", template)
        #expect(await guest.desk.untilAsked(1))
        let document = try #require(guest.desk.asked.first)
        #expect(document.name == "Invoice")
        #expect(document.copies == 2)
        #expect(document.sides == .longEdge)
        #expect(document.isGrey)
        #expect(document.paper == GuestPrintDocument.Paper(width: 21000, height: 29700))
        #expect(guest.desk.contents == [Data(GuestSide.pdf)])
        let attributes = try FileManager.default.attributesOfItem(atPath: document.file.path(percentEncoded: false))
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        #expect(try await guest.state(of: id).state == 4)

        guest.desk.answer(.printed)
        try await guest.until(id, is: 9)
        #expect(try await guest.state(of: id).reason == "job-completed-successfully")
        #expect(guest.reports.list == [.ended("Invoice", .printed)])
        #expect(guest.spooled.isEmpty)
    }

    @Test func asksAboutOneJobAtATime() async throws {
        let guest = GuestSide()
        let first = try await guest.submit("One")
        let second = try await guest.submit("Two")
        #expect(await guest.desk.untilAsked(1))
        #expect(guest.desk.asked.map(\.name) == ["One"])
        guest.desk.answer(.cancelled)
        #expect(await guest.desk.untilAsked(2))
        #expect(guest.desk.asked.map(\.name) == ["One", "Two"])
        #expect(try await guest.state(of: first).reason == "job-canceled-at-device")
        #expect(try await guest.state(of: second).state == 4)
        await guest.printer.stop()
        #expect(guest.reports.list == [.ended("One", .cancelled), .ended("Two", .withdrawn), .stopped])
        #expect(guest.spooled.isEmpty)
    }

    @Test func theGuestTakesAJobBack() async throws {
        let guest = GuestSide()
        let first = try await guest.submit("One")
        let second = try await guest.submit("Two")
        #expect(await guest.desk.untilAsked(1))
        for id in [second, first] {
            let answer = try await guest.send(
                GuestSide.request(.cancelJob, [IPPAttribute("job-id", .integer(id))]))
            #expect(answer.code == IPPStatus.ok.rawValue)
            try await guest.until(id, is: 7)
            #expect(try await guest.state(of: id).reason == "job-canceled-by-user")
        }
        #expect(guest.desk.asked.count == 1)
        let again = try await guest.send(GuestSide.request(.cancelJob, [IPPAttribute("job-id", .integer(first))]))
        #expect(again.code == IPPStatus.notPossible.rawValue)
        let unknown = try await guest.state(of: 1)
        #expect(unknown.status == IPPStatus.notFound.rawValue)
    }

    @Test func saysOnceThatAJobWaitsForAWindow() async throws {
        let guest = GuestSide(desk: FakePrintDesk(hasWindow: false))
        _ = try await guest.submit("Invoice\u{202E}\u{07}")
        #expect(await guest.desk.untilAsked(1))
        #expect(guest.reports.list == [.waits("Invoice\\u{202e}\\u{7}")])
        await guest.printer.stop()
    }

    @Test func abortsWhatIsNoPDF() async throws {
        let guest = GuestSide()
        let id = try await guest.submit(document: Array("%!PS-Adobe".utf8))
        #expect(try await guest.state(of: id).state == 8)
        #expect(guest.desk.asked.isEmpty)
        #expect(guest.reports.list == [.ended("Invoice", .failed("it is not a PDF"))])
        #expect(guest.spooled.isEmpty)
    }

    @Test func refusesWhatThePrinterDoesNotTake() async throws {
        let guest = GuestSide()
        let format = IPPAttribute("document-format", .mimeType("image/pwg-raster"))
        #expect(try await guest.send(GuestSide.request(.validateJob, [format])).code == 0x040A)
        let compression = IPPAttribute("compression", .keyword("gzip"))
        #expect(try await guest.send(GuestSide.request(.validateJob, [compression])).code == 0x040F)
        let staple = [IPPAttribute("finishings", .enumeration(4))]
        let loose = try await guest.send(GuestSide.request(.validateJob, job: staple))
        #expect(loose.code == IPPStatus.okIgnored.rawValue)
        #expect(loose.first(IPPGroup.unsupported)?.attributes == staple)
        let fidelity = IPPAttribute("ipp-attribute-fidelity", .boolean(true))
        let strict = try await guest.send(GuestSide.request(.validateJob, [fidelity], job: staple))
        #expect(strict.code == IPPStatus.notSupportedHere.rawValue)
        #expect(strict.first(IPPGroup.unsupported)?.attributes == staple)
        #expect(try await guest.send(GuestSide.request(.validateJob, major: 3)).code == 0x0503)
        var unknown = GuestSide.request(.validateJob)
        unknown.code = 0x4000
        #expect(try await guest.send(unknown).code == IPPStatus.operationNotSupported.rawValue)
        var bare = GuestSide.request(.validateJob)
        bare.groups[0].attributes.removeFirst()
        #expect(try await guest.send(bare).code == IPPStatus.badRequest.rawValue)
        #expect(await guest.printer.jobs.isEmpty)
    }

    @Test func holdsNoMoreThanItsJobsAndItsSpace() async throws {
        let guest = GuestSide()
        for number in 1...PrintLimits.waitingJobs {
            _ = try await guest.submit("\(number)")
        }
        let next = try await guest.send(GuestSide.request(.createJob))
        #expect(next.code == IPPStatus.busy.rawValue)
        await guest.printer.stop()
        #expect(try await guest.send(GuestSide.request(.createJob)).code == IPPStatus.busy.rawValue)

        let full = GuestSide(freeSpace: { PrintLimits.freeSpace })
        #expect(try await full.send(GuestSide.request(.createJob)).code == IPPStatus.busy.rawValue)
    }

    @Test func keepsTheLatestSettledJobs() async throws {
        let guest = GuestSide(desk: FakePrintDesk(Array(repeating: .printed, count: 60)))
        var ids: [Int32] = []
        for number in 1...PrintLimits.settledJobs + 2 {
            ids.append(try await guest.submit("\(number)"))
            #expect(await guest.desk.untilAsked(number))
            if number < PrintLimits.settledJobs { try await guest.until(ids[number - 1], is: 9) }
        }
        try await guest.until(ids[ids.count - 1], is: 9)
        #expect(await guest.printer.jobs.count == PrintLimits.settledJobs)
        #expect(try await guest.state(of: ids[0]).status == IPPStatus.notFound.rawValue)
    }

    @Test func givesUpOnAJobWhoseDocumentDoesNotCome() async throws {
        let clock = ManualClock()
        let guest = GuestSide(timing: MacPrinter.Timing(clock: clock))
        let created = try await guest.send(GuestSide.request(.createJob))
        let id = try #require(created.first(IPPGroup.job)?["job-id"]?.values.first?.number)
        #expect(created.first(IPPGroup.job)?["job-state-reasons"]?.values.first?.string == "job-incoming")
        #expect(await clock.untilSleeper(dueAt: ManualClock.Instant(offset: .seconds(60))))
        clock.advance(by: .seconds(60))
        try await guest.until(id, is: 8)
        let late = try await guest.send(GuestSide.document(of: id), document: GuestSide.pdf)
        #expect(late.code == IPPStatus.notPossible.rawValue)
    }

    @Test func listsJobsByWhatTheyAre() async throws {
        let guest = GuestSide(desk: FakePrintDesk([.printed]))
        let done = try await guest.submit("Done")
        try await guest.until(done, is: 9)
        let open = try await guest.submit("Open")
        let waiting = try await guest.send(GuestSide.request(.getJobs))
        #expect(waiting.groups.filter { $0.tag == IPPGroup.job }.map { $0["job-id"]?.values.first?.number } == [open])
        let completed = IPPAttribute("which-jobs", .keyword("completed"))
        let ended = try await guest.send(GuestSide.request(.getJobs, [completed]))
        #expect(ended.groups.filter { $0.tag == IPPGroup.job }.map { $0["job-id"]?.values.first?.number } == [done])
        let mine = try await guest.send(GuestSide.request(.cancelMyJobs))
        #expect(mine.code == IPPStatus.ok.rawValue)
        try await guest.until(open, is: 7)
    }

    // Get-Job-Attributes of a job an earlier worker had: Windows is told it is gone, never shown another's.
    @Test func aLaterWorkerNumbersItsJobsAnew() async throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = GuestSide(timing: MacPrinter.Timing(date: { start }))
        let second = GuestSide(timing: MacPrinter.Timing(date: { start + 60 }))
        let old = try await first.submit()
        #expect(try await second.submit() > old)
        #expect(try await second.state(of: old).status == IPPStatus.notFound.rawValue)
    }
}

extension GuestSide {
    // Asks for the job as Windows does, until it is in `state`.
    func until(_ id: Int32, is state: Int32) async throws {
        while try await self.state(of: id).state != state {
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
