import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Testing

// An agent sees that a machine goes out through a proxy, and where, without the username (ADR-0301).
@Suite(.timeLimit(.minutes(1))) struct VirtualMachineToolboxProxyTests {
    @Test func vmInfoNamesTheProxy() async throws {
        let store = FakeMachineStore()
        let harness = Harness(store: store)
        let proxy = NetworkProxy(kind: .socks5, host: "proxy.example.com", port: 1080, username: "ana")
        try await store.update(
            MachineConfiguration(
                name: "dev", operatingSystem: .linux, cpuCount: 2, memorySize: 2 << 30, diskSize: 8 << 30,
                network: .vpnCompatible(macAddress: .randomLocallyAdministered(), proxy: proxy),
                account: GuestAccount(user: "me")))
        let info = try await harness.callTool("vm_info", ["vm": "dev"])
        let text = (info["content"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
        #expect(
            text.contains(
                "Its connections go out through the SOCKS5 proxy at proxy.example.com:1080, which it signs in to"),
            "\(text)")
        ToolResultCheck.check(info, tool: "vm_info")
    }
}
