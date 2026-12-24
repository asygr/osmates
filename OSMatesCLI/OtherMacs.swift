import ArgumentParser
import Darwin
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesMacClient
import OSMatesMobileApplication
import OSMatesMobileDomain
import OSMatesPlatform
import OSMatesXPC

// Other Macs over their remote API (ADR-0279).
enum OtherMacsCommand {
    static func serve(mac: String, profile: AgentProfile) async throws {
        // Only a person at the other Mac gives an agent from here more than that.
        guard profile == .full || profile == .readOnly else {
            throw ValidationError(
                "--profile doesn't work with --mac. Give the agent its tools on the other Mac, in Permissions.")
        }
        let service = makeService()
        let lines = AgentLines(LineSocket(try await service.connect(.agent(mac: mac)), limit: AgentLines.longest))
        do throws(MacFailure) {
            try await lines.run(input: StandardInputLines().lines) { line in
                FileHandle.standardOutput.write(line + Data("\n".utf8))
            }
        } catch {
            throw ServiceError.remoteUnavailable(error.reason(mac))
        }
    }

    static func pair(to address: String) async throws {
        let service = makeService()
        let pairing = RelayedPairing(macs: service) { LineSocket($0, limit: $1) }
        do throws(PairingFailure) {
            let conversation = try await pairing.ask(address)
            defer { conversation.close() }
            print("Do both Macs show \(conversation.digits)? [y/N] ", terminator: "")
            guard readLine()?.lowercased().hasPrefix("y") == true else {
                await conversation.cancel()
                throw .otherDigits
            }
            print("Choose Allow on the other Mac.")
            guard let mac = KnownMac(try await conversation.allowed()) else { throw .notSaved }
            do { try await service.addKnownMac(mac) } catch { throw .notSaved }
            print(
                "Paired with \(mac.name) (\(mac.id)). Its machines show in OSMates' library, and `osmates mcp --mac "
                    + "\(GuestText.quoted(mac.name))` drives them.")
        } catch {
            printError("Can't pair with \(address): \(error.reason(address)).")
            throw ExitCode.failure
        }
    }

    static func list() async throws {
        for mac in try await makeService().knownMacs(after: nil, waiting: .zero).macs {
            let place = (mac.lastAddress ?? mac.addresses.first)?.text ?? ""
            print("\(mac.name) (\(mac.id)): this Mac reaches it at \(place), key \(mac.fingerprint.short)")
        }
    }

    // Nil when this Mac connects to no Mac of that name.
    static func forget(_ name: String) async throws -> DeviceReference? {
        let service = makeService()
        let macs = try await service.knownMacs(after: nil, waiting: .zero).macs
        guard macs.contains(where: { $0.id.rawValue == name || $0.name == name }) else { return nil }
        return try await service.forgetKnownMac(name)
    }
}
