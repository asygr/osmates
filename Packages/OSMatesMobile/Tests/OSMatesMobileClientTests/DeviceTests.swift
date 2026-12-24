import Foundation
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesMobileKeys
import OSMatesMobileTesting
import Security
import Testing

@Suite(.timeLimit(.minutes(1))) struct DeviceTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "macs-\(UUID().uuidString)")

    @Test func theListComesBackAsItWasWritten() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try await MacFile(folder: folder).load().isEmpty)
        let macs = [PairedMac.sample(), .sample("mini", name: "Mac mini")]
        try await MacFile(folder: folder).save(macs)

        #expect(try await MacFile(folder: folder).load() == macs)
        let file = folder.appending(path: "Macs.json")
        #expect(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func aBrokenListIsNotAnEmptyOne() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: folder.appending(path: "Macs.json"))

        await #expect(throws: DecodingError.self) { _ = try await MacFile(folder: folder).load() }
    }

    @Test func theCertificateHoldsTheKeyItWasMadeFor() async throws {
        let keys = try MemoryKeys(hasPasscode: false)
        let set = try await keys.forPairing(isFirst: true)
        var certificate: SecCertificate?
        SecIdentityCopyCertificate(set.tls.identity, &certificate)

        let made = try #require(certificate)
        let key = try #require(TLSIdentity.publicKey(of: made))
        #expect(key.x963Representation == set.tls.publicKey.x963Representation)
        #expect(set.confirmation == nil)
    }

    // Its form, signature and dates, as a TLS server judges a client's certificate.
    @Test func theCertificateIsValidForAClient() throws {
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256] as CFDictionary
        let key = try #require(SecKeyCreateRandomKey(attributes, nil))
        var certificate: SecCertificate?
        SecIdentityCopyCertificate(try TLSIdentity(key: key).identity, &certificate)
        let made = try #require(certificate)

        var trust: SecTrust?
        SecTrustCreateWithCertificates(made, SecPolicyCreateSSL(false, nil), &trust)
        let judged = try #require(trust)
        SecTrustSetAnchorCertificates(judged, [made] as CFArray)
        SecTrustSetNetworkFetchAllowed(judged, false)
        var error: CFError?
        #expect(SecTrustEvaluateWithError(judged, &error), "\(String(describing: error))")
        #expect(SecCertificateCopySubjectSummary(made) as String? == "OSMates")
    }

    @Test func keptAnswersComeBack() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = QuestionFile(folder: folder)
        let kept = KeptQuestions(
            answers: [
                SentAnswer(
                    id: "a1", question: QuestionReference(macID: "studio", questionID: "q1"), answer: .deny,
                    isConfirmed: false, sealed: "s", expiresAt: Date(timeIntervalSince1970: 1_800_000_000))
            ], wantsNotifications: true)
        try await file.save(kept)
        #expect(try await QuestionFile(folder: folder).load() == kept)
    }
}
