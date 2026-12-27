import Foundation
import OSMatesTesting
import Testing

@testable import OSMatesPrinting

@Suite(.timeLimit(.minutes(1))) struct PrintExchangeTests {
    private let describe = GuestSide.request(.getPrinterAttributes).encoded()

    @Test func answersOneRequestAndEndsTheConnection() async throws {
        let (head, body) = try await GuestSide().exchange(GuestSide.http(describe))
        #expect(head.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(head.contains("Content-Type: application/ipp"))
        #expect(head.contains("Cache-Control: no-cache"))
        #expect(head.contains("Connection: close"))
        #expect(head.contains("Content-Length: \(body.count)"))
    }

    @Test func servesOnlyIPPForItsOwnAddress() async throws {
        let guest = GuestSide()
        for (request, status) in [
            (GuestSide.http(describe, method: "GET"), "405"), (GuestSide.http(describe, target: "/"), "404"),
            (GuestSide.http(describe, target: "/ipp/printer"), "404"),
            (GuestSide.http(describe, host: "rebound.example:631"), "421"),
            (GuestSide.http(describe, type: "text/plain"), "415"),
            (GuestSide.http(describe, extra: "Content-Encoding: gzip\r\n"), "415"),
            (GuestSide.http([1, 2, 3]), "400"), (GuestSide.http([]), "400"),
            (GuestSide.http([2, 0, 0, 11, 0, 0, 0, 1, 0]), "400"),
            (Data("nonsense\r\n\r\n".utf8), "400"),
        ] {
            let (head, body) = try await guest.exchange(request)
            #expect(head.hasPrefix("HTTP/1.1 \(status) "), "\(head)")
            #expect(body.isEmpty)
        }
        #expect(guest.desk.asked.isEmpty)
    }

    // As Windows' driver sends a document.
    @Test func takesAChunkedDocumentAndSaysToContinue() async throws {
        let guest = GuestSide()
        let created = try await guest.send(GuestSide.request(.createJob))
        let id = try #require(created.first(IPPGroup.job)?["job-id"]?.values.first?.number)
        let message = GuestSide.document(of: id).encoded()
        let head =
            "POST /ipp/print HTTP/1.1\r\nHost: 127.79.83.53:631\r\nContent-Type: application/ipp\r\n"
            + "Transfer-Encoding: chunked\r\nExpect: 100-continue\r\n\r\n"
        let pair = FakeConnectionPair()
        async let served: Void = guest.printer.serve(pair.forward)
        try pair.client.write(Data(head.utf8))
        let first = try #require(try await pair.client.read())
        #expect(String(decoding: first, as: UTF8.self) == "HTTP/1.1 100 Continue\r\n\r\n")
        for piece in [Array(message.prefix(20)), Array(message.dropFirst(20)) + GuestSide.pdf.prefix(3)] {
            try pair.client.write(Data("\(String(piece.count, radix: 16))\r\n".utf8) + Data(piece) + Data("\r\n".utf8))
        }
        let rest = Array(GuestSide.pdf.dropFirst(3))
        try pair.client.write(
            Data("\(String(rest.count, radix: 16))\r\n".utf8) + Data(rest) + Data("\r\n0\r\n\r\n".utf8))
        let answer = try await pair.client.readAll()
        #expect(String(decoding: answer.prefix(15), as: UTF8.self) == "HTTP/1.1 200 OK")
        pair.client.finish()
        await served
        #expect(await guest.desk.untilAsked(1))
        #expect(guest.desk.contents == [Data(GuestSide.pdf)])
        await guest.printer.stop()
    }

    @Test func aBrokenConnectionAbortsItsJob() async throws {
        let guest = GuestSide()
        let created = try await guest.send(GuestSide.request(.createJob))
        let id = try #require(created.first(IPPGroup.job)?["job-id"]?.values.first?.number)
        let whole = GuestSide.http(GuestSide.document(of: id).encoded() + GuestSide.pdf)
        let pair = FakeConnectionPair()
        try pair.client.write(whole.dropLast(4))
        pair.client.finish()
        await guest.printer.serve(pair.forward)
        #expect(pair.client.wasReset)
        #expect(try await guest.state(of: id).state == 8)
        #expect(guest.desk.asked.isEmpty)
        #expect(guest.spooled.isEmpty)
    }

    @Test func aSilentConnectionEnds() async throws {
        let clock = ManualClock()
        let guest = GuestSide(timing: MacPrinter.Timing(clock: clock))
        let pair = FakeConnectionPair()
        try pair.client.write(Data("POST /ipp/print".utf8))
        async let served: Void = guest.printer.serve(pair.forward)
        #expect(await clock.untilSleeper(dueAt: ManualClock.Instant(offset: .seconds(10))))
        clock.advance(by: .seconds(10))
        await served
        #expect(pair.client.wasReset)
    }
}
