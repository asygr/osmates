import Foundation
import OSMatesDomain
import Testing

// A machine's proxy on the VPN Compatible network (ADR-0301).
@Suite struct NetworkProxyTests {
    static let address = MACAddress("5a:94:ef:e4:0c:ee")!
    static let signedIn = NetworkProxy(kind: .socks5, host: "proxy.example.com", port: 1080, username: "ana")

    @Test(arguments: [
        ("socks5://proxy.example.com:1080", NetworkProxy(kind: .socks5, host: "proxy.example.com", port: 1080)),
        ("HTTP://10.0.0.1:3128/", NetworkProxy(kind: .http, host: "10.0.0.1", port: 3128)),
        ("socks5://ana@[fd00::1]:1080", NetworkProxy(kind: .socks5, host: "fd00::1", port: 1080, username: "ana")),
    ])
    func readsAnAddress(_ text: String, _ proxy: NetworkProxy) throws {
        #expect(try NetworkProxy(parsing: text) == proxy)
    }

    @Test(arguments: [
        ("proxy.example.com:1080", NetworkProxyError.notAnAddress), ("https://proxy.example.com:443", .notAnAddress),
        ("socks5://proxy.example.com:1080/path", .notAnAddress),
        ("socks5://ana:secret@p.example:1080", .passwordInAddress),
        ("socks5://proxy.example.com", .invalidPort), ("socks5://proxy.example.com:0", .invalidPort),
        ("http://10.0.0.300:3128", .invalidHost("10.0.0.300")),
        ("http://a%3Ab@proxy.example.com:3128", .invalidUsername),
    ])
    func refusesAnotherText(_ text: String, _ error: NetworkProxyError) {
        #expect(throws: error) { try NetworkProxy(parsing: text) }
        #expect(!error.description.contains("secret"))
    }

    @Test func describesItselfWithoutTheUsername() {
        #expect(Self.signedIn.description == "socks5://proxy.example.com:1080")
        #expect(NetworkProxy(kind: .http, host: "fd00::1", port: 3128).endpoint == "[fd00::1]:3128")
    }

    @Test func aUsernameAndAPasswordComeTogether() {
        let open = NetworkProxy(kind: .http, host: "proxy.example.com", port: 3128)
        #expect(throws: Never.self) { try NetworkProxy.check(password: nil, for: open) }
        #expect(throws: Never.self) { try NetworkProxy.check(password: "pw", for: Self.signedIn) }
        #expect(throws: NetworkProxyError.passwordWithoutUsername) { try NetworkProxy.check(password: "pw", for: open) }
        #expect(throws: NetworkProxyError.needsPassword(username: "ana")) {
            try NetworkProxy.check(password: nil, for: Self.signedIn)
        }
        #expect(throws: NetworkProxyError.invalidPassword) {
            try NetworkProxy.check(password: String(repeating: "p", count: 256), for: Self.signedIn)
        }
    }

    // A machine made before proxies were has none and still opens.
    @Test func anAttachmentWithoutOneDecodes() throws {
        let without = NetworkAttachment.vpnCompatible(macAddress: Self.address)
        let data = try JSONEncoder().encode(without)
        #expect(!String(decoding: data, as: UTF8.self).contains("proxy"))
        #expect(try JSONDecoder().decode(NetworkAttachment.self, from: data) == without)
        let with = NetworkAttachment.vpnCompatible(macAddress: Self.address, proxy: Self.signedIn)
        #expect(try JSONDecoder().decode(NetworkAttachment.self, from: try JSONEncoder().encode(with)) == with)
    }

    @Test func aChangeNeedsAShutDownVPNCompatibleMachine() throws {
        let change = MachineSettingChange.proxy(Self.signedIn, password: "pw")
        #expect(change.timing == .whileStopped)
        var machine = MachineSettingChangeTests.machine(.linux)
        machine.network = .nat(macAddress: Self.address)
        #expect(throws: NetworkProxyError.needsVPNCompatible) {
            try change.validate(for: MachineSettingChangeTests.spec(of: machine))
        }
        machine.network = .vpnCompatible(macAddress: Self.address)
        try change.validate(for: MachineSettingChangeTests.spec(of: machine))
        change.apply(to: &machine)
        #expect(machine.network == .vpnCompatible(macAddress: Self.address, proxy: Self.signedIn))
        #expect(!change.description.contains("pw") && !change.description.contains("ana"))
    }

    @Test func staysWithVPNCompatibleAndGoesWithIt() {
        var machine = MachineSettingChangeTests.machine(.linux)
        machine.network = .vpnCompatible(macAddress: Self.address, proxy: Self.signedIn)
        MachineSettingChange.network(.vpnCompatible).apply(to: &machine)
        #expect(machine.network?.proxy == Self.signedIn)
        MachineSettingChange.network(.nat).apply(to: &machine)
        MachineSettingChange.network(.vpnCompatible).apply(to: &machine)
        #expect(machine.network == .vpnCompatible(macAddress: Self.address))
    }

    @Test func theTrailHasNoUsernameOrPassword() throws {
        #expect(
            AuditDetail.settingChange(.proxy(Self.signedIn, password: "pw"))
                == ["proxy": "socks5://proxy.example.com:1080"])
        #expect(AuditDetail.settingChange(.proxy(nil)) == ["proxy": "none"])
    }
}
