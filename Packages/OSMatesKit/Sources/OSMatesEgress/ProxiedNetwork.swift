import Foundation
import OSMatesApplication
import OSMatesDomain

// A network whose connections leave the Mac through a proxy alone (ADR-0301), in the program that has its TCP/IP stack:
// the worker's relays and lookups go through that program too, never out on their own.
public struct ProxiedNetwork: Sendable {
    // Where the program gives each name the guest asks for an address, as the proxy resolves the names.
    public var names: IPRange
    // Nil, or a stream that ends at once, when the proxy opens no connection.
    public var connect: @Sendable (_ address: IPAddress, _ port: UInt16) -> (any HostStream)?

    public init(names: IPRange, connect: @escaping @Sendable (IPAddress, UInt16) -> (any HostStream)?) {
        self.names = names
        self.connect = connect
    }
}

// Asks the program's own DNS at the gateway, over TCP (RFC 1035 4.2.2).
struct ProxiedNameResolver: NameResolving {
    static let wait = DNSLookupBudget.resolverWait

    let network: ProxiedNetwork
    let gateway: IPAddress

    func resolve(_ name: AskedName, type: UInt16, answer: @escaping @Sendable (NameResolution) -> Void) {
        guard case .name(let name) = name, !name.isLocallyServed else { return answer(.noSuchRecord) }
        Task { [network, gateway] in
            guard let stream = network.connect(gateway, 53) else { return answer(.failed) }
            let limit = Task {
                try await Task.sleep(for: Self.wait)
                stream.close(reset: true)
            }
            let resolution = (try? await Self.ask(stream, name: name.text, type: type)) ?? .failed
            limit.cancel()
            stream.close(reset: false)
            answer(resolution)
        }
    }

    private static func ask(_ stream: any HostStream, name: String, type: UInt16) async throws -> NameResolution {
        let query = DNSMessage(
            id: .random(in: .min ... .max), flags: 0x0100,
            questions: [DNSMessage.Question(name: name, type: type, recordClass: 1)], answers: [], authority: [],
            additional: [], edns: nil
        ).encoded()
        try await stream.write(Data([UInt8(query.count >> 8), UInt8(query.count & 0xFF)] + query))
        var bytes: [UInt8] = []
        while bytes.count < 2 || bytes.count < 2 + (Int(bytes[0]) << 8 | Int(bytes[1])) {
            guard let read = try await stream.read(upTo: 65537) else { return .failed }
            bytes += read
        }
        let message = try DNSMessage.parse(Array(bytes[2...]))
        guard [DNSMessage.ResponseCode.noError, DNSMessage.ResponseCode.nameError].contains(message.responseCode)
        else { return .failed }
        let records = message.answers.map {
            ResolvedRecord(name: $0.name, type: $0.type, ttl: $0.ttl, data: $0.data)
        }
        return records.isEmpty ? .noSuchRecord : .records(records)
    }
}
