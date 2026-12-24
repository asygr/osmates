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

    static func recorded(_ picture: Data) -> FakeContents.Recorded {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        func step(
            _ id: String, _ action: Components.Schemas.ActivityStep.ActionPayload.Value1Payload,
            _ event: Components.Schemas.ActivityStep.EventPayload.Value1Payload
        ) -> Components.Schemas.ActivityStep {
            .init(
                id: id, time: start, actor: .init(kind: .init(.agent), name: "Claude Code"), action: .init(action),
                event: .init(event), title: "A step", outcome: .init(.done))
        }
        return .init(
            .init(
                id: "r1", agent: "Claude Code", startedAt: start, endedAt: start + 60,
                endReason: .init(.sessionEnded), stepCount: 2, sizeBytes: Int64(picture.count), videos: []),
            steps: [
                .init(step: step("1", .look, .lookedAtScreen), pictureId: "p1"),
                .init(step: step("2", .run, .ranProgram)),
            ],
            media: ["p1": picture])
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
            .init(
                client: client, alpha: "a1", beta: "b1",
                delayShutDown: { mac.api.changeMac { $0.pace = .milliseconds(100) } },
                record: { picture in
                    mac.api.changeMac { $0.recordings["a1"] = [Self.recorded(picture)] }
                }))
    }
}
