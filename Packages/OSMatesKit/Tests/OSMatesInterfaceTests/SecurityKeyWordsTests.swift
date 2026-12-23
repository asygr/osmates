import OSMatesDomain
import OSMatesInterface
import Testing

// The security key's question on the machine window (ADR-0199).
@Suite struct SecurityKeyWordsTests {
    @Test func wordsNameTheMachineAndTheSite() {
        let question = SecurityKeyQuestion(
            machine: "win11", purpose: .register(site: "webauthn.io", account: "alice"))
        #expect(SecurityKeyWords.title(question.purpose).contains("“webauthn.io”"))
        let message = SecurityKeyWords.message(question)
        #expect(message.contains("“win11”") && message.contains("“alice”"))
        let reason = SecurityKeyWords.reason(question)
        #expect(reason.contains("webauthn.io") && reason.contains("“win11”"))
        #expect(!SecurityKeyWords.account("").isEmpty)
        let picks = SecurityKeyQuestion(machine: "win11", purpose: .signIn(site: "webauthn.io", accounts: ["a", "b"]))
        #expect(SecurityKeyWords.message(picks).contains("“win11”") && SecurityKeyWords.message(picks) != message)
    }
}
