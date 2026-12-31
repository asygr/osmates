import CryptoKit
import Foundation
import OSMatesApplication
import OSMatesDomain

// What Android's own programs print, as the port's answers.
enum AndroidAnswers {
    // The image stands for the build: adbd comes with it.
    static func identity(_ output: Data) throws -> GuestAgentIdentity {
        let lines = try lines(of: output, count: 3)
        let build = SHA256.hash(data: Data(lines[1].utf8)).map { String(format: "%02x", $0) }.joined()
        do {
            let identity = GuestAgentIdentity(
                version: "Android \(lines[0])", build: try GuestAgentBuild(build), system: .android,
                architecture: lines[2])
            try identity.validate()
            return identity
        } catch {
            throw ADBProtocolError("a version or an architecture that isn't one")
        }
    }

    static func info(_ output: Data) throws -> GuestInfo {
        let lines = try lines(of: output, count: 4)
        let field = { (text: String) in
            GuestText.cut(GuestText.printable(text), maximumBytes: GuestInfo.maximumField).text
        }
        // "2: eth0    inet 10.0.2.15/24 brd 10.0.2.255 scope global eth0"
        let addresses = lines.dropFirst(4).lazy.compactMap { line -> GuestAddress? in
            let words = line.split(separator: " ")
            guard words.count >= 4, words[2] == "inet" || words[2] == "inet6",
                let address = words[3].split(separator: "/").first.map(String.init), IPAddress(address) != nil,
                words[1].utf8.count <= GuestInfo.maximumInterface
            else { return nil }
            return GuestAddress(interface: GuestText.printable(String(words[1])), address: address)
        }
        return GuestInfo(
            hostname: field(lines[0]), operatingSystem: "Android \(field(lines[1]))", kernel: field(lines[2]),
            addresses: Array(addresses.prefix(GuestInfo.maximumAddresses)),
            time: Double(lines[3]).flatMap { (0..<4e9).contains($0) ? Date(timeIntervalSince1970: $0) : nil })
    }

    // "Physical size: 1080x2400", the display as it is made, whichever way the screen is turned.
    static func panel(_ output: Data) throws -> (width: Int, height: Int) {
        let line = try lines(of: output, count: 1)[0]
        let name = "Physical size: "
        let sides = line.dropFirst(name.count).split(separator: "x", omittingEmptySubsequences: false).map { Int($0) }
        guard line.hasPrefix(name), sides.count == 2, let width = sides[0], let height = sides[1],
            (1...65_535).contains(width), (1...65_535).contains(height)
        else { throw ADBProtocolError("a display's size that isn't one") }
        return (width, height)
    }

    static func screenTurn(_ output: Data) throws -> ScreenTurn {
        let line = try lines(of: output, count: 1)[0]
        guard let turn = ScreenTurn.allCases.first(where: { line == "mCurrentRotation=ROTATION_\($0.rawValue)" })
        else { throw ADBProtocolError("a rotation that isn't one") }
        return turn
    }

    // "0 connected" or "1 nc: connect: Connection refused", as each ends, and "PING name (address)" for a name found.
    static func networkCheck(_ output: Data, targets: [String], lookup: Bool) -> NetworkCheck {
        let lines = String(decoding: output, as: UTF8.self).split(separator: "\n")
        let probes = targets.enumerated().map { index, target -> NetworkProbe in
            guard let line = lines.first(where: { $0.hasPrefix("\(index) ") }) else {
                return NetworkProbe(target: target, outcome: .timedOut)
            }
            let words = line.drop { $0 != " " }.dropFirst()
            if words == "connected" { return NetworkProbe(target: target, outcome: .connected) }
            let outcome: NetworkProbe.Outcome =
                words.hasSuffix("refused") ? .refused : words.hasSuffix("Timeout") ? .timedOut : .unreachable
            let error = GuestText.cut(GuestText.printable(String(words)), maximumBytes: GuestInfo.maximumField).text
            return NetworkProbe(target: target, outcome: outcome, error: error)
        }
        let found = lines.contains { $0.hasPrefix("PING ") }
        return NetworkCheck(
            probes: probes,
            lookups: lookup ? [NameLookup(server: "Android's resolver", outcome: found ? .answered : .timedOut)] : [])
    }

    static func digest(_ output: Data) throws -> GuestFileDigest {
        let words = String(decoding: output, as: UTF8.self).split { $0 == "\n" || $0 == " " }
        guard words.count >= 2, let size = UInt64(words[0]),
            String(words[1]).isASCIIHex(count: 64, allowingUppercase: false)
        else { throw ADBProtocolError("a digest that isn't SHA-256") }
        return GuestFileDigest(size: size, sha256: String(words[1]))
    }

    static func listeningPorts(_ output: Data) -> ListeningPorts {
        let listeners = String(decoding: output, as: UTF8.self).split(separator: "\n").lazy.compactMap(listener)
        let some = Array(listeners.prefix(ListeningPorts.maximumListeners + 1))
        return ListeningPorts(
            listeners: Array(some.prefix(ListeningPorts.maximumListeners)),
            truncated: some.count > ListeningPorts.maximumListeners)
    }

    // "0: 0100007F:1F90 00000000:0000 0A ... uid": addresses in the CPU's order by words of 32 bits, 0A for LISTEN.
    private static func listener(_ line: Substring) -> GuestListener? {
        let words = line.split(separator: " ")
        guard words.count >= 8, words[3] == "0A", let uid = UInt32(words[7]) else { return nil }
        let local = words[1].split(separator: ":")
        guard local.count == 2, let port = UInt16(local[1], radix: 16), port > 0,
            [8, 32].contains(local[0].utf8.count), local[0].utf8.count == local[0].count
        else { return nil }
        var bytes: [UInt8] = []
        var rest = local[0]
        while !rest.isEmpty {
            guard let word = UInt32(rest.prefix(8), radix: 16) else { return nil }
            withUnsafeBytes(of: word.littleEndian) { bytes.append(contentsOf: $0) }
            rest = rest.dropFirst(8)
        }
        let isMapped = bytes.count == 16 && bytes.prefix(10).allSatisfy { $0 == 0 } && bytes[10...11] == [0xFF, 0xFF]
        let address =
            bytes.count == 4 || isMapped
            ? IPAddress(bytes.suffix(4).map(String.init).joined(separator: "."))
            : IPv6Address(bytes: bytes).map(IPAddress.ipv6)
        // Apps' uids start at 10000.
        return address.map { GuestListener(address: $0, port: port, system: uid % 100_000 < 10_000) }
    }

    // The first lines a script writes, one for each command.
    private static func lines(of output: Data, count: Int) throws -> [String] {
        var lines = String(decoding: output, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        // What follows the last line's end is no line.
        if lines.last?.isEmpty == true { lines.removeLast() }
        guard lines.count >= count else { throw ADBProtocolError("an answer of \(lines.count) lines") }
        return lines.map(String.init)
    }
}
