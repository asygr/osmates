import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import OSMatesTesting
import Testing

// Over the real supervisor, so osmatesd keeps the recipient the shown key gives (ADR-0260 point 15).
@MainActor
@Suite(.timeLimit(.minutes(1))) struct RecoveryKeyModelTests {
    let keys = FakeDeviceKeyStore()
    let settings = FakeLibrarySettings()
    let library: MachineLibrary
    let model: RecoveryKeyModel

    init() {
        library = .fake(settings: settings, deviceKeys: keys)
        model = RecoveryKeyModel(
            service: VirtualMachineSupervisor(
                networks: FakeNetworkProvider(), launcher: FakeWorkerLauncher(), library: library,
                hostNetwork: FakeHostNetwork(), processes: FakeProcessMonitor(), processIdentifier: 100, version: "1.0")
        )
    }

    @Test func theKeyShownOnceIsTheOneThisMacIsSealedTo() async throws {
        await model.create()
        let made = try #require(model.made)
        #expect(made.resealing == RecoveryKeyResealing(resealed: 0, notResealed: []))
        let secret = try #require(RecoveryKey.secret(fromText: made.text))
        #expect(try keys.recoveryRecipient() == RecoveryRecipient(try #require(RecoveryKey(secret))))
        #expect(library.recoveryKeyStatus == RecoveryKeyStatus(made: true))
        model.close()
        #expect(model.made == nil)
    }

    // osmatesd may keep a key and fail after, so the key stays shown and Try Again sends the same one.
    @Test func aKeyStaysShownWhenItsCallFailsAndTryAgainSendsItAgain() async throws {
        keys.fail(with: ServiceError.invalidInput("The keychain is locked."))
        await model.create()
        let shown = try #require(model.made)
        #expect(shown.resealing == nil && model.failure != nil)

        keys.fail(with: nil)
        await model.create()

        #expect(model.made?.text == shown.text && model.made?.resealing != nil && model.failure == nil)
        let secret = try #require(RecoveryKey.secret(fromText: shown.text))
        #expect(try keys.recoveryRecipient() == RecoveryRecipient(try #require(RecoveryKey(secret))))
    }

    @Test func notNowEndsTheOfferOnly() async throws {
        settings.setRecoveryKeyOffer(.firstSealing, made: [.firstSealing])
        await model.skip()
        #expect(library.recoveryKeyStatus == RecoveryKeyStatus(made: false))
        #expect(settings.madeRecoveryKeyOffers == [.firstSealing])
    }
}
