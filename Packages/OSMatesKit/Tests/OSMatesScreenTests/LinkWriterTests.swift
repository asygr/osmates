import Foundation
import OSMatesDomain
import OSMatesPlatform
import OSMatesScreenWire
import Testing

@testable import OSMatesScreen

// What goes to the process with the WebSocket, over a real socket pair.
@Suite(.timeLimit(.minutes(1))) struct LinkWriterTests {
    // The session lets go of the writer at its end, and the peer had not read yet.
    @Test func theCloseGoesOutBehindAMessageHalfWritten() async throws {
        let (local, remote) = try SocketPairs.screens()
        let (begun, behind) = (Data(repeating: 3, count: 3 << 20), Data([4]))
        do {
            let writer = LinkWriter(local)
            #expect(writer.send(.send(begun)) && writer.send(.send(behind)))
            writer.end(.inputTooLate)
        }
        let peer = SocketPairs.screen(remote)
        defer { peer.close() }
        var links: [ScreenLink] = []
        for await data in peer.messages { links.append(try ScreenLink.decode(data)) }
        #expect(links.count == 2 && links.first == .send(begun))
        #expect(links.last == .end(ScreenClose.inputTooLate.rawValue))
    }
}
