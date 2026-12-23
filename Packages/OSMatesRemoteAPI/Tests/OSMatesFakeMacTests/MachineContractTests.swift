import CryptoKit
import Foundation
import OSMatesFakeMac
import OSMatesRemoteAPI
import OSMatesRemoteContract
import OSMatesRemoteProtocol
import OpenAPIRuntime
import Testing

// The fake Mac against what the real one is held to in OSMatesRemoteTests.
@Suite(.timeLimit(.minutes(1))) struct MachineContractTests {
    static func machine(_ id: String, _ name: String, _ state: Components.Schemas.MachineState.Value1Payload)
        -> Components.Schemas.Machine
    {
        .init(
            summary: .init(
                id: id, name: name, state: .init(state), system: .init(.linux), cpuCount: 2, memoryBytes: 2 << 30,
                diskBytes: 8 << 30, isTemplate: false, actions: []),
            displays: [], keyCombinations: [], guest: .init(agentState: .init(.running)),
            hardware: .init(sharedFolders: [], usbDevices: []))
    }

    @Test(arguments: MachineContract.allCases) func theFakeMacKeepsIt(_ contract: MachineContract) async throws {
        let confirmation = P256.Signing.PrivateKey()
        var contents = FakeContents()
        contents.pace = .milliseconds(1)
        contents.machines = [Self.machine("a1", "Alpha", .running), Self.machine("b1", "Beta", .off)]
        (contents.snapshots, contents.undo) = ([:], [:])
        for machine in contents.machines {
            contents.settings[machine.summary.id] = FakeContents.usualSettings(
                name: machine.summary.name, cpuCount: 2, memoryBytes: 2 << 30, diskBytes: 8 << 30)
            contents.usage[machine.summary.id] = .init(diskBytes: 8 << 30, usedBytes: 1 << 30)
        }
        contents.catalog = [
            .init(
                id: "debian", title: "Debian 13", system: .init(.linux), kind: .init(.system), isAvailable: true,
                password: .init(.required), takesUserName: false)
        ]
        let mac = try FakeMac(
            caller: Caller(id: "phone", kind: .device, confirmationKey: confirmation.publicKey), contents: contents)
        let client = mac.client([
            ProblemMiddleware(),
            ConfirmationMiddleware(macID: mac.id, keyID: confirmation.publicKey.thumbprint) {
                try confirmation.signature(for: $0).rawRepresentation
            },
        ])
        try await contract.check(
            .init(client: client, alpha: "a1", beta: "b1") {
                mac.api.changeMac { $0.pace = .milliseconds(100) }
            })
    }
}
