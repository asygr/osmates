import Foundation
import OSMatesApplication
import OSMatesContracts
import OSMatesDomain
import OSMatesTesting
import Testing

@testable import OSMatesXPC

@Suite struct MessageStackTests {
    // An unboxed enum's Debug decoder takes stack for every case's payload at once, and an overflow ends the program
    // with SIGBUS, so the decoding runs in a process of its own.
    @Test func decodesEveryMessageOnADispatchThreadsStack() async {
        ExitTestParent.claim()
        await #expect(processExitsWith: .success) {
            let bodies = try Self.bodies()
            let decoding = Thread {
                do {
                    for body in bodies { try body() }
                    exit(EXIT_SUCCESS)
                } catch {
                    exit(EXIT_FAILURE)
                }
            }
            decoding.stackSize = 512 << 10
            decoding.start()
            while true { try await Task.sleep(for: .seconds(1)) }
        }
    }

    static func bodies() throws -> [@Sendable () throws -> Void] {
        let failures = ServiceErrorSamples.all
        let messages: [any MessageRoundTripTests.Message] =
            try MessageRoundTripTests.messages() + failures.map(DaemonReply.failure) + failures.map(WorkerReply.failure)
            + [importedMachine(), createdMachine()]
        return try messages.map { try decoding($0) }
    }

    static func decoding<Sent: MessageRoundTripTests.Message>(_ message: Sent) throws -> @Sendable () throws -> Void {
        let sent = XPCDictionaryBox(dictionary: try MessageEnvelope.encode(message))
        return { _ = try MessageEnvelope.decode(Sent.self, from: sent.dictionary) }
    }

    static func importedMachine() -> DaemonReply {
        var machine = MachineConfiguration(
            name: "debian", cpuCount: 2, memorySize: 4 << 30, diskSize: 64 << 30,
            network: .nat(macAddress: MACAddress.randomLocallyAdministered()), account: GuestAccount(user: "me"))
        machine.imported = ImportRecord(.linuxSample(), identity: .new)
        return .job(
            JobStatus(
                id: JobID(), kind: .createMachine, summary: "Import debian", machine: "debian", state: .succeeded,
                result: .machine(MachineDetails(machine))))
    }

    static func createdMachine() -> DaemonReply {
        var machine = MachineConfiguration(
            name: "linux-test", cpuCount: 2, memorySize: 4 << 30, diskSize: 64 << 30,
            network: .nat(macAddress: MACAddress.randomLocallyAdministered()), account: GuestAccount(user: "me"))
        machine.source = ImageSource(image: AgentTemplate.image)
        return .job(
            JobStatus(
                id: JobID(), kind: .createMachine, summary: "Create linux-test", machine: "linux-test",
                state: .succeeded,
                result: .machine(MachineDetails(machine))))
    }
}
