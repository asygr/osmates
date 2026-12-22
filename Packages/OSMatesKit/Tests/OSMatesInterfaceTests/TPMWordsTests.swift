import OSMatesInterface
import Testing

// Give It a New TPM… names what Windows loses before the person confirms it (ADR-0260 point 16).
@Suite struct TPMWordsTests {
    @Test func aNewTPMSaysWhatGoes() {
        let words = ConfirmationWords.newTPM(machine: "win")
        #expect(words.title == "Give “win” a new TPM?" && words.action == "Give It a New TPM")
        for lost in ["BitLocker", "Windows Hello", "passkeys", "You can’t undo this."] {
            #expect(words.message.contains(lost), "\(lost)")
        }
        #expect(LibraryWords.newTPMFailure(machine: "win") == "win could not get a new TPM")
    }
}
