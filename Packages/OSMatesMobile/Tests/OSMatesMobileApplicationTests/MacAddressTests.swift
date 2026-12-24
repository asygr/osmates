import OSMatesMobileDomain
import Testing

@Suite struct MacAddressTests {
    @Test(arguments: [
        ("mac-studio.local", "mac-studio.local", 7331), (" 192.168.1.20 ", "192.168.1.20", 7331),
        ("192.168.1.20:8000", "192.168.1.20", 8000), ("fd00::1", "fd00::1", 7331), ("[fd00::1]:8000", "fd00::1", 8000),
    ]) func reads(_ text: String, host: String, port: Int) {
        #expect(MacAddress(text) == MacAddress(host: host, port: port))
    }

    @Test(arguments: [
        "", " ", "mac studio", "https://mac.local", "mac.local/path", "mac.local?x", "me@mac.local", "mac.local:",
        "mac.local:0", "mac.local:99999", "mac.local#a", String(repeating: "a", count: 254),
    ]) func refuses(_ text: String) {
        #expect(MacAddress(text) == nil)
    }

    @Test func showsThePortOnlyWhereItIsUnusual() {
        #expect(MacAddress(host: "a").shortText == "a")
        #expect(MacAddress(host: "a", port: 1).shortText == "a:1")
        #expect(MacAddress(host: "fd00::1").text == "[fd00::1]:7331")
    }
}
