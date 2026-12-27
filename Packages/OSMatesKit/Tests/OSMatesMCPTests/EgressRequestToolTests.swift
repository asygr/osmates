import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesMCP
import OSMatesTesting
import Testing

// ADR-0242 and ADR-0243 as an agent's client sees them.
extension VirtualMachineToolboxTests {
    func refuse(_ destination: String, port: UInt16) async throws {
        let id = try await harness.supervisor.info(of: "alpine").status.id
        try await harness.supervisor.record(
            .egressBlocked(EgressBlock(destination: destination, port: port, transport: .tcp, reason: .noRule)),
            for: id)
    }

    // Recorded while the program runs: the result counts only refusals from a second before the job's start.
    @Test func aRefusalWhileAProgramRanIsThePersonsChoice() async throws {
        try await startMachine()
        control.guest.responder = { _ in
            try? await self.refuse("example.com", port: 443)
            return GuestCommandResult(exitCode: 0)
        }

        let result = try await harness.callTool("vm_exec", ["vm": "alpine", "argv": ["curl", "https://example.com"]])

        #expect(text(result).contains("While it ran, its network access refused tcp"), "\(text(result))")
        #expect(text(result).contains(":443 on purpose: no rule allows it."))
        #expect(text(result).contains(VirtualMachineToolbox.refusalWords))
        let refused = try #require(result["structuredContent"]?["egressRefused"]?.arrayValue)
        #expect(refused.count == 1 && refused.first?["port"] == 443)
        ToolResultCheck.check(result, tool: "vm_exec")
    }

    @Test func aProgramWithoutRefusalsSaysNoneOfIt() async throws {
        try await startMachine()

        let result = try await harness.callTool("vm_exec", ["vm": "alpine", "argv": ["true"]])

        #expect(!text(result).contains(VirtualMachineToolbox.refusalWords))
        #expect(result["structuredContent"]?["egressRefused"] == nil)
    }

    @Test func theEventsSayARefusalIsThePersonsChoice() async throws {
        try await startMachine()
        try await refuse("example.com", port: 443)

        let result = try await harness.callTool("vm_events", ["vm": "alpine"])

        #expect(text(result).contains("its network access refused tcp"))
        #expect(text(result).contains(VirtualMachineToolbox.refusalWords))
    }
}

@Suite(.timeLimit(.minutes(1))) struct EgressRequestToolTests {
    func allowlisted(_ harness: GatedHarness) async throws {
        _ = try await harness.supervisor.change(
            .egress(.replace(EgressPolicy(mode: .allowlist, rules: [try EgressRule("pypi.org")]))), of: "dev")
    }

    // The person allows the machine, then the destination, while the call waits.
    @Test func aRequestAsksThePersonThenAddsTheRule() async throws {
        let harness = try await GatedHarness()
        try await allowlisted(harness)
        harness.allowEverything()

        let result = try await harness.call(
            1, "vm_egress", ["vm": "dev", "request": "example.com", "reason": "curl example.com for the test"])

        #expect(result["isError"] != true)
        let text = result["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        #expect(text.contains("dev's network access lets out example.com now."), "\(text)")
        #expect(try await harness.supervisor.info(of: "dev").egress?.policy.rules.count == 2)
        let dev = try await harness.supervisor.info(of: "dev").status.id
        let asked = try await harness.access.approvals(after: nil, waiting: .zero).map(\.subject)
        #expect(
            asked == [
                .machine(dev, name: "dev", shares: []),
                .destination(
                    dev, name: "dev", rule: try EgressRule("example.com"), reason: "curl example.com for the test"),
            ])
    }

    @Test func aRequestNeedsAReasonAndGoesAlone() async throws {
        let harness = try await GatedHarness()
        try await allowlisted(harness)

        let noReason = try await harness.call(1, "vm_egress", ["vm": "dev", "request": "example.com"])
        #expect(noReason["isError"] == true)
        let withMode = try await harness.call(
            2, "vm_egress", ["vm": "dev", "request": "example.com", "reason": "x", "mode": "blocked"])
        #expect(withMode["isError"] == true)
        let reasonAlone = try await harness.call(3, "vm_egress", ["vm": "dev", "reason": "x"])
        #expect(reasonAlone["isError"] == true)
        #expect(try await harness.access.approvals(after: nil, waiting: .zero).isEmpty, "nothing asked the person")
    }

    // The person's own vm_info names the agents; an agent's names none.
    @Test func vmInfoSaysWhatTheMachineReaches() async throws {
        let harness = try await GatedHarness()
        try await allowlisted(harness)

        let person = VirtualMachineToolbox.describe(try await harness.supervisor.info(of: "dev"))
        #expect(person.description.contains("What dev reaches past its disks:"))
        #expect(person.description.contains("- Network: allowed destinations only, 1 rule"))
        #expect(person.description.contains("- Agents that may act on it: none"))

        try await harness.allowUse()
        let reach = try #require(try await harness.gate.info(of: "dev", includingSpace: false).reach)
        #expect(reach.agents == nil)
        let lines = VirtualMachineToolbox.describe(reach, of: "dev")
        #expect(!lines.contains { $0.contains("Agents") })
    }
}

// Every combination of settings gives one line for nothing reached, or one line a part (ADR-0243).
@Suite struct ReachWordsTests {
    @Test func linesFollowTheReach() {
        let parts: [MachineReach] = [
            MachineReach(network: .init(mode: .blocked, rules: 0)),
            MachineReach(clipboard: .off, dragAndDrop: false, network: .init(mode: .blocked, rules: 0), agents: nil),
            MachineReach(network: .init(mode: .allowlist, rules: 3)),
            MachineReach(
                shares: [.init(name: "src", readOnly: false), .init(name: "docs", readOnly: true)], clipboard: .both,
                dragAndDrop: true, macPrinter: true, network: .init(mode: .open, rules: 0), credentials: ["github"],
                usbDevices: [USBDeviceKey(vendorID: 0x046d, productID: 0xc52b, name: "Receiver")],
                forwards: [PortForward(hostPort: 8080, guestPort: 80)],
                agents: [.init(client: "claude-code", viewOnly: true)]),
        ]
        for reach in parts {
            let lines = VirtualMachineToolbox.describe(reach, of: "dev")
            if reach.reachesNothing {
                #expect(lines.first?.hasPrefix("dev reaches nothing past its disks") == true)
                #expect(lines.count == (reach.agents == nil ? 1 : 2))
            } else {
                #expect(lines.first == "What dev reaches past its disks:")
                let rows =
                    5 + (reach.clipboard == nil ? 0 : 1) + (reach.dragAndDrop == nil ? 0 : 1)
                    + (reach.macPrinter == nil ? 0 : 1) + (reach.agents == nil ? 0 : 1)
                #expect(lines.count == 1 + rows, "\(lines)")
            }
        }
        let full = VirtualMachineToolbox.describe(parts[3], of: "dev")
        #expect(full.contains("- Shared folders: src (reads and writes), docs (reads only)"))
        #expect(full.contains("- Clipboard: both ways"))
        #expect(full.contains("- Drag and drop: on"))
        #expect(full.contains("- Network: open"))
        #expect(full.contains("- Credentials: github"))
        #expect(full.contains("- USB devices: Receiver"))
        #expect(full.contains("- Port forwards: tcp 8080 to localhost:80 in the guest"))
        #expect(full.contains("- Agents that may act on it: claude-code (view only)"))
    }
}
