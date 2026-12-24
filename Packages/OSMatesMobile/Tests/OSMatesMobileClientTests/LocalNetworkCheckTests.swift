import Network
import OSMatesMobileDomain
import Testing

@testable import OSMatesMobileClient

// The values an iPhone gave with Local Network off, and the ones that look like them.
@Suite(.timeLimit(.minutes(1))) struct LocalNetworkCheckTests {
    @Test func aNameThatMayNotBeLookedUpIsADenial() {
        #expect(LocalNetworkCheck.isDenial(.dns(-65570), .notAvailable))
    }

    @Test func anAddressSaysItInItsPath() {
        #expect(LocalNetworkCheck.isDenial(.posix(.ENETDOWN), .localNetworkDenied))
    }

    @Test func otherFailuresAreNone() {
        #expect(!LocalNetworkCheck.isDenial(.posix(.ECONNREFUSED), .notAvailable))
        #expect(!LocalNetworkCheck.isDenial(.posix(.ENETDOWN), .notAvailable))
        // No such record: the name isn't on this network.
        #expect(!LocalNetworkCheck.isDenial(.dns(-65554), .notAvailable))
        #expect(!LocalNetworkCheck.isDenial(.dns(-65554), nil))
    }

    @Test func addressesThatOnlyRefuseAreNotDenied() async {
        let refusing = MacAddress(host: "127.0.0.1", port: 1)
        #expect(await !LocalNetworkCheck().isDenied(for: [refusing, refusing]))
        #expect(await !LocalNetworkCheck().isDenied(for: []))
    }
}
