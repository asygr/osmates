import OSMatesTesting
import Testing

@testable import OSMatesPrinting

@Suite struct IPPMessageTests {
    private let message = IPPMessage(
        major: 2, minor: 0, code: 5, requestID: 9,
        groups: [
            IPPGroup(
                IPPGroup.operation,
                [
                    IPPAttribute("attributes-charset", .charset("utf-8")),
                    IPPAttribute("requested-attributes", [.keyword("copies"), .keyword("media-col")]),
                ]),
            IPPGroup(
                IPPGroup.job,
                [
                    IPPAttribute(
                        "media-col",
                        .collection([
                            IPPAttribute(
                                "media-size",
                                .collection([
                                    IPPAttribute("x-dimension", .integer(20999)),
                                    IPPAttribute("y-dimension", .integer(29699)),
                                ])),
                            IPPAttribute("media-type", .keyword("stationery")),
                        ])),
                    IPPAttribute("copies", .integer(2)),
                ]),
        ])

    @Test(arguments: [1, 2, 7, 4096]) func readsWhatItWrote(piece: Int) throws {
        let bytes = message.encoded() + [1, 2, 3]
        var decoder = IPPDecoder()
        var read: (message: IPPMessage, rest: [UInt8])?
        var offset = 0
        while read == nil, offset < bytes.count {
            read = try decoder.feed(bytes[offset..<min(offset + piece, bytes.count)])
            offset += piece
        }
        let (whole, rest) = try #require(read)
        #expect(whole == message)
        #expect(rest + bytes[min(offset, bytes.count)...] == [1, 2, 3])
    }

    // RFC 8010 A.1's kind of request, byte for byte.
    @Test func writesTheWireFormat() {
        let message = IPPMessage(
            major: 1, minor: 1, code: 2, requestID: 1,
            groups: [IPPGroup(1, [IPPAttribute("a", [.keyword("b"), .integer(-2)])])])
        #expect(
            message.encoded() == [
                1, 1, 0, 2, 0, 0, 0, 1, 1, 0x44, 0, 1, 97, 0, 1, 98, 0x21, 0, 0, 0, 4, 0xFF, 0xFF, 0xFF, 0xFE, 3,
            ])
    }

    @Test(
        arguments: [
            // An attribute before any group, a value before any attribute, a member outside a collection, an end without a
            // start, a group in a collection, a name longer than 255, the reserved group.
            [0x44, 0, 1, 97, 0, 0], [1, 0x44, 0, 0, 0, 0], [1, 0x4A, 0, 0, 0, 1, 97], [1, 0x37, 0, 0, 0, 0],
            [1, 0x34, 0, 1, 97, 0, 0, 3], [1, 0x44, 1, 0], [0],
        ] as [[UInt8]])
    func refusesWhatIsNotAMessage(_ bytes: [UInt8]) {
        var decoder = IPPDecoder()
        #expect {
            _ = try decoder.feed(([2, 0, 0, 0x0B, 0, 0, 0, 1] + bytes)[...])
        } throws: { error in
            if case .malformed = error as? IPPRefusal { true } else { false }
        }
    }

    @Test func boundsDepthItemsAndBytes() {
        let header: [UInt8] = [2, 0, 0, 0x0B, 0, 0, 0, 1, 1]
        let collection: [UInt8] = [0x34, 0, 1, 97, 0, 0]
        let nested: [UInt8] = [0x4A, 0, 0, 0, 1, 97, 0x34, 0, 0, 0, 0]
        var deep = IPPDecoder()
        #expect(throws: IPPRefusal.malformed("collections are nested too deep")) {
            _ = try deep.feed((header + collection + Array(repeating: nested, count: 4).flatMap { $0 })[...])
        }
        var many = IPPDecoder()
        let small: [UInt8] = [0x22, 0, 1, 97, 0, 1, 1]
        #expect(throws: IPPRefusal.tooLarge) {
            _ = try many.feed((header + Array(repeating: small, count: 2001).flatMap { $0 })[...])
        }
        var long = IPPDecoder()
        let text: [UInt8] = [0x41, 0, 1, 97, 0x7F, 0xFF] + Array(repeating: 65, count: 0x7FFF)
        #expect(throws: IPPRefusal.tooLarge) {
            _ = try long.feed((header + text + text + text)[...])
        }
    }

    @Test func readsTextWithALanguage() {
        let bytes: [UInt8] = [0, 2, 101, 110, 0, 3, 97, 98, 99]
        #expect(IPPValue(tag: 0x36, content: .bytes(bytes)).string == "abc")
        #expect(IPPValue(tag: 0x36, content: .bytes([0, 9, 1])).string == nil)
    }

    @Test func cutsTextBetweenCharacters() {
        let name = IPPValue.name(String(repeating: "é", count: 200))
        #expect(name.string == String(repeating: "é", count: 127))
    }
}
