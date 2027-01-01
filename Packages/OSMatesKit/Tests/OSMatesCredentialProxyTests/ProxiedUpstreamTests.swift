import Foundation
import Network
import OSMatesApplication
import OSMatesDomain
import Synchronization
import Testing

@testable import OSMatesCredentialProxy

// The service's side of a machine behind a proxy: the proxy gets the service's name, which the Mac never looks up, and
// a refusal ends the connection rather than making it another way (ADR-0301).
@Suite(.timeLimit(.minutes(1))) struct ProxiedUpstreamTests {
    // RFC 1928 with RFC 1929, up to its request, which it refuses.
    final class SOCKSServer: Sendable {
        struct Request: Equatable {
            var signIn: [UInt8]
            var destination: [UInt8]
        }

        private let listener: NWListener
        private let taken = Mutex<[Request]>([])
        private let queue = DispatchQueue(label: "com.osmates.tests.socks")

        init() throws {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return }
                connection.start(queue: self.queue)
                Task { try await self.serve(connection) }
            }
        }

        deinit { listener.cancel() }

        var requests: [Request] { taken.withLock { $0 } }

        func start() async throws -> UInt16 {
            listener.start(queue: queue)
            while listener.port?.rawValue ?? 0 == 0 { try await Task.sleep(for: .milliseconds(10)) }
            return listener.port!.rawValue
        }

        private func serve(_ connection: NWConnection) async throws {
            let offered = try await Self.read(2, from: connection)
            _ = try await Self.read(Int(offered[1]), from: connection)
            connection.send(content: Data([5, 2]), completion: .idempotent)
            var signIn = try await Self.read(2, from: connection)
            signIn += try await Self.read(Int(signIn[1]) + 1, from: connection)
            signIn += try await Self.read(Int(signIn.last!), from: connection)
            connection.send(content: Data([1, 0]), completion: .idempotent)
            var destination = try await Self.read(5, from: connection)
            destination += try await Self.read(Int(destination[4]) + 2, from: connection)
            taken.withLock { [signIn, destination] in
                $0.append(Request(signIn: signIn, destination: destination))
            }
            connection.send(content: Data([5, 5, 0, 1, 0, 0, 0, 0, 0, 0]), completion: .idempotent)
        }

        private static func read(_ count: Int, from connection: NWConnection) async throws -> [UInt8] {
            try await withCheckedThrowingContinuation { done in
                connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                    if let data, data.count == count {
                        done.resume(returning: Array(data))
                    } else {
                        done.resume(throwing: error ?? NWError.posix(.ECONNRESET))
                    }
                }
            }
        }
    }

    private static let host = CredentialHost(name: "service.invalid")

    private func connect(through proxy: NetworkProxy, password: String?) async -> UpstreamFailure? {
        do {
            _ = try await NetworkUpstream().connect(
                to: Self.host, policy: .open, through: ProxyAccess(proxy: proxy, password: password))
            return nil
        } catch {
            return error as? UpstreamFailure
        }
    }

    @Test func theProxyGetsTheNameAndTheSignIn() async throws {
        let server = try SOCKSServer()
        let port = try await server.start()
        let failure = await connect(
            through: NetworkProxy(kind: .socks5, host: "127.0.0.1", port: port, username: "ana"), password: "pw")
        #expect(failure?.type == .destinationUnavailable)
        let name = Array(Self.host.name.utf8)
        let request = try #require(server.requests.first)
        #expect(request.signIn == [1, 3] + Array("ana".utf8) + [2] + Array("pw".utf8))
        #expect(request.destination == [5, 1, 0, 3, UInt8(name.count)] + name + [1, 187])
    }

    @Test(arguments: NetworkProxy.Kind.allCases) func aProxyThatIsDownEndsIt(_ kind: NetworkProxy.Kind) async {
        // Port 1 on the Mac, where nothing listens.
        let failure = await connect(through: NetworkProxy(kind: kind, host: "127.0.0.1", port: 1), password: nil)
        #expect(
            failure
                == UpstreamFailure(
                    .destinationUnavailable, "The machine's proxy did not open a connection to service.invalid."))
    }
}
