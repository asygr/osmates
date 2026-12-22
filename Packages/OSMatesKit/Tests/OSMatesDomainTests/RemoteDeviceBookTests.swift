import Foundation
import OSMatesDomain
import Testing

@Suite struct RemoteDeviceBookTests {
    static func mac(_ number: Int, name: String = "Laptop") -> PairedMac {
        PairedMac(name: name, fingerprint: DeviceFingerprint(spki: Data("\(number)".utf8)), pairedAt: .now)
    }

    @Test func keepsTheLast256RemovedKeys() {
        var book = RemoteDeviceBook()
        let macs = (0..<300).map { Self.mac($0) }
        for mac in macs { _ = book.pair(mac) }
        for mac in macs { book.remove(mac) }
        #expect(book.paired.isEmpty)
        #expect(book.removed == macs.suffix(256).map(\.fingerprint))
    }

    @Test func aKeyThatPairsAgainIsNoLongerRemovedAndOneThatStayedKeepsItsID() {
        var book = RemoteDeviceBook()
        let first = book.pair(Self.mac(1))
        #expect(book.pair(Self.mac(1, name: "Desk")).id == first.id && book.paired.map(\.name) == ["Desk"])
        book.remove(first)
        #expect(book.removed == [first.fingerprint])
        #expect(book.pair(Self.mac(1)).id != first.id && book.removed.isEmpty)
    }

    @Test func readsWhatAnEarlierVersionWrote() throws {
        var book = RemoteDeviceBook(thisMac: Self.mac(1).fingerprint, paired: [], removed: [Self.mac(2).fingerprint])
        let written = try JSONEncoder().encode(book)
        #expect(try JSONDecoder().decode(RemoteDeviceBook.self, from: written) == book)
        var fields = try #require(try JSONSerialization.jsonObject(with: written) as? [String: Any])
        fields["removed"] = nil
        book = try JSONDecoder().decode(
            RemoteDeviceBook.self, from: try JSONSerialization.data(withJSONObject: fields))
        #expect(book == RemoteDeviceBook(thisMac: Self.mac(1).fingerprint))
    }
}
