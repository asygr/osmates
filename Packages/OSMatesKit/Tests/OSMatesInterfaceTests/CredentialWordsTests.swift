import Foundation
import OSMatesDomain
import OSMatesInterface
import OSMatesPresentation
import Testing

@Suite struct CredentialWordsTests {
    static let end = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func aPlaceSaysWhereInTheRequestTheValueGoes() {
        let bearer = CredentialWords.place(.header(field: "Authorization", prefix: "Bearer "))
        #expect(bearer.contains("Authorization") && bearer.contains("“Bearer ”"))
        #expect(CredentialWords.place(.header(field: "x-api-key", prefix: nil)).contains("x-api-key"))
        #expect(CredentialWords.place(.query(parameter: "key")).contains("key"))
        let use = CredentialUse(host: CredentialHost(name: "registry.example.com", port: 8443), place: .basic)
        #expect(CredentialWords.use(use) == "registry.example.com:8443, " + CredentialWords.place(.basic))
    }

    @Test func aRowSaysItsHostsAndItsVariable() {
        let uses = ["api.github.com", "github.com"].map { CredentialUse(host: CredentialHost(name: $0), place: .basic) }
        var definition = CredentialDefinition(name: "github", uses: uses)
        let hosts = ["api.github.com", "github.com"].formatted(.list(type: .and))
        #expect(CredentialWords.line(of: CredentialSummary(definition)) == "For \(hosts)")
        definition.variable = "GH_TOKEN"
        #expect(CredentialWords.line(of: CredentialSummary(definition)) == "For \(hosts), in GH_TOKEN")
    }

    @Test func aGrantSaysUntilWhen() {
        let states: [CredentialsModel.GrantState] = [
            .until(Self.end), .untilStop, .always, .expired(Self.end), .endedAtStop(Self.end),
        ]
        let words = states.map { CredentialWords.state($0, machine: "dev") }
        #expect(Set(words).count == states.count)
        for index in [0, 3, 4] {
            #expect(words[index].contains(Formats.precise(Self.end)), "\(words[index])")
        }
        #expect(words[1].contains("“dev”") && words[4].contains("“dev”"))
    }

    @Test func removingSaysWhereItIsRevokedFirst() throws {
        let definition = CredentialDefinition(
            name: "gh", uses: [CredentialUse(host: CredentialHost(name: "github.com"), place: .basic)])
        var credential = CredentialSummary(definition)
        let alone = CredentialWords.removeMessage(credential)
        let grant = CredentialGrant(credential: definition.id, expiry: .never)
        credential.grants = [
            CredentialGrantSummary(machine: "dev", machineID: VirtualMachineID(), grant: grant, at: .now),
            CredentialGrantSummary(machine: "web", machineID: VirtualMachineID(), grant: grant, at: .now),
        ]
        let list = ["“dev”", "“web”"].formatted(.list(type: .and))
        let words = CredentialWords.removeMessage(credential)
        #expect(words.contains(list) && words != alone)
    }

    // The guest's reason is its own, escaped (ADR-0102).
    @Test func theAuthoritysStateIsTheGuestsClaim() {
        #expect(CredentialWords.trust(.unavailable(reason: "no tool\u{1B}[31m")).contains("\u{1B}") == false)
    }
}
