import Foundation
import Testing

@testable import OSMatesDomain

@Suite struct ScreenLinkTests {
    private static let links: [(ScreenLink, [UInt8])] = [
        (.opened, [0x01, 0, 0, 0, 0]),
        (.received(Data([7, 8]), at: 0x0102_0304_0506_0708), [0x02, 0, 0, 0, 10, 1, 2, 3, 4, 5, 6, 7, 8, 7, 8]),
        (.roundTrip(300), [0x03, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0, 1, 0x2C]),
        (.send(Data([9])), [0x41, 0, 0, 0, 1, 9]),
        (.read(70_000), [0x42, 0, 0, 0, 4, 0, 1, 0x11, 0x70]),
        (.end(4001), [0x43, 0, 0, 0, 2, 0x0F, 0xA1]),
    ]

    @Test func eachLinkHasItsBytes() throws {
        for (link, bytes) in Self.links {
            #expect(link.encoded == Data(bytes))
            #expect(try ScreenLink.decode(Data(bytes)) == link)
            // As it lies in a longer buffer.
            #expect(try ScreenLink.decode(Data([0, 0] + bytes).dropFirst(2)) == link)
        }
    }

    @Test(
        arguments: [
            [], [0x01], [0x01, 0, 0, 0, 1, 0], [0x02, 0, 0, 0, 7, 0, 0, 0, 0, 0, 0, 0], [0x03, 0, 0, 0, 0],
            [0x42, 0, 0, 0, 3, 0, 0, 0], [0x43, 0, 0, 0, 0], [0x7F, 0, 0, 0, 0],
        ] as [[UInt8]])
    func otherBytesAreMalformed(_ bytes: [UInt8]) {
        #expect(throws: ScreenLink.Malformed()) { try ScreenLink.decode(Data(bytes)) }
    }
}
