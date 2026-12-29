import Darwin
import Foundation
import OSMatesDomain
import Testing

// A Debian machine on the VPN Compatible network, on each engine (ADR-0300): what it reaches, the rules of its filter,
// the ways in that go through its agent, and its network after its helper ended and after a suspension.
extension IntegrationTests {
    @Suite(.serialized) struct VPNCompatibleNetworks {
        let environment = IntegrationEnvironment.current

        func machine(_ engine: String, _ options: [String] = [], in environment: IntegrationEnvironment) throws
            -> String
        {
            let name = "vpn-\(engine.prefix(4))-\(UUID().uuidString.prefix(6).lowercased())"
            try IntegrationEnvironment.run(
                environment.cli,
                [
                    "vm", "create", name, "--memory", "2G", "--disk", "8G", "--user", "osmates", "--engine", engine,
                    "--network", "vpn-compatible",
                ] + options)
            try environment.run(environment.cli, "vm", "start", name, "--wait", "agent")
            return name
        }

        // curl's exit status.
        func curl(_ url: String, in machine: String, _ environment: IntegrationEnvironment, _ options: String...)
            throws -> Int32?
        {
            let result = try environment.exec(
                machine, ["curl", "-sS", "-o", "/dev/null", "--max-time", "10"] + options + [url])
            if result.exitCode != 0 { print("curl \(url): \(String(decoding: result.standardError, as: UTF8.self))") }
            return result.exitCode
        }

        static func helpers() throws -> [Int32] {
            let found = try IntegrationEnvironment.finished(URL(filePath: "/usr/bin/pgrep"), ["-x", "osmates-net"])
            return String(decoding: found.outputData, as: UTF8.self).split(whereSeparator: \.isNewline)
                .compactMap { Int32($0) }
        }

        @Test(.timeLimit(.minutes(20)), arguments: ["virtualization", "hypervisor"])
        func reachesWhatTheMacReachesAndNotItsLoopback(engine: String) async throws {
            let environment = try #require(environment)
            let before = Set(try Self.helpers())
            let name = try machine(engine, in: environment)
            defer { environment.remove(name) }
            let addresses = try environment.guestOutput(name, "ip", "-brief", "address")
            #expect(addresses.contains("192.168.127.2/24"), "\(addresses)")
            #expect(addresses.contains("fd6f:736d:6174:6573:"), "\(addresses)")
            #expect(try curl("https://example.com", in: name, environment, "-4") == 0)
            #expect(try environment.exec(name, ["ping", "-c", "2", "-W", "3", "1.1.1.1"]).exitCode == 0)

            let server = try ByteServer(size: 64 << 20, ipv6: false)
            defer { server.stop() }
            #expect(try curl("http://192.168.127.1:\(server.port)/", in: name, environment) == 7, "the gateway")
            #expect(try curl("http://127.0.0.1:\(server.port)/", in: name, environment) == 7, "the guest's own")

            let ssh = try IntegrationEnvironment.finished(
                environment.cli, ["ssh", name, "--", "-o", "BatchMode=yes", "-n", "true"])
            #expect(ssh.status == 0, "\(String(decoding: ssh.errorData, as: UTF8.self))")

            // Its helper, and the one that takes its place.
            let first = try #require(Set(try Self.helpers()).subtracting(before).first)
            kill(first, SIGKILL)
            let started = ContinuousClock.now
            let returned = try await environment.eventually(timeout: .seconds(30)) {
                try curl("https://1.1.1.1", in: name, environment) == 0
            }
            #expect(returned, "a successor carries the network")
            print("\(engine): the network was back \(ContinuousClock.now - started) after its helper was killed.")

            try environment.run(environment.cli, "vm", "suspend", name)
            try environment.run(environment.cli, "vm", "start", name, "--wait", "agent")
            let resumed = try await environment.eventually(timeout: .seconds(60)) {
                try curl("https://1.1.1.1", in: name, environment) == 0
            }
            #expect(resumed, "after a suspension")
            try await environment.stopsAndWaits(name)
            #expect(Set(try Self.helpers()).subtracting(before).isEmpty, "no helper outlives its machine")
        }

        // Port 80 and DNS over TCP go to the helper's listeners, and from there to the worker's relays.
        @Test(.timeLimit(.minutes(20)), arguments: ["virtualization", "hypervisor"])
        func keepsTheFiltersRules(engine: String) async throws {
            let environment = try #require(environment)
            let name = try machine(engine, ["--egress", "allowlist", "--allow", "example.com"], in: environment)
            defer { environment.remove(name) }
            #expect(try curl("https://example.com", in: name, environment, "-4") == 0)
            #expect(try curl("http://example.com", in: name, environment, "-4") == 0)
            #expect(try curl("https://example.org", in: name, environment) == 6)
            let refused = ContinuousClock.now
            #expect(try curl("https://1.0.0.1", in: name, environment) != 0)
            #expect(ContinuousClock.now - refused < .seconds(2), "refused fast")
            let answer = try environment.guestOutput(name, "python3", "-c", Self.queryOverTCP)
            #expect(answer == "0 3", "example.com answered, example.org refused: \(answer)")
            let pipelined = try environment.guestOutput(name, "python3", "-c", Self.secondHost)
            #expect(pipelined.hasPrefix("reset"), "a second Host on one connection: \(pipelined)")
        }

        // The response codes of two names asked on one connection.
        static let queryOverTCP = """
            import socket, struct
            s = socket.create_connection(("192.168.127.1", 53), 10)
            def ask(name):
                q = struct.pack(">HHHHHH", 7, 0x100, 1, 0, 0, 0)
                q += b"".join(bytes([len(p)]) + p.encode() for p in name.split(".")) + b"\\0\\0\\1\\0\\1"
                s.sendall(struct.pack(">H", len(q)) + q)
                want = struct.unpack(">H", s.recv(2, socket.MSG_WAITALL))[0]
                return s.recv(want, socket.MSG_WAITALL)[3] & 15
            print(ask("example.com"), ask("example.org"))
            """

        static let secondHost = """
            import socket
            s = socket.create_connection(("example.com", 80), 10)
            s.sendall(b"GET / HTTP/1.1\\r\\nHost: example.com\\r\\n\\r\\n")
            s.recv(1)
            s.sendall(b"GET / HTTP/1.1\\r\\nHost: example.org\\r\\n\\r\\n")
            try:
                while s.recv(65536):
                    pass
                print("closed")
            except ConnectionResetError:
                print("reset")
            """
    }
}
