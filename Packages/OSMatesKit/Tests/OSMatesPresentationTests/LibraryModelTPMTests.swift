import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import OSMatesTesting
import Synchronization
import Testing

// Use Recovery Key… and Give It a New TPM… from the library, sent as `osmates vm authorize` sends them (ADR-0260
// point 16).
extension LibraryModelTests {
    final class TPMKeys: TPMKeyService {
        struct Call: Equatable {
            var machine: String
            var authorization: TPMAuthorization
            var recoveryKey: Data?
        }

        let calls = Mutex<[Call]>([])
        let failure: ServiceError?

        init(failing failure: ServiceError? = nil) {
            self.failure = failure
        }

        func authorizeTPM(of machine: String, with authorization: TPMAuthorization, recoveryKey: Data?) async throws {
            calls.withLock { $0.append(Call(machine: machine, authorization: authorization, recoveryKey: recoveryKey)) }
            if let failure { throw failure }
        }

        func createRecoveryKey(_ recipient: RecoveryRecipient) async throws -> RecoveryKeyResealing {
            RecoveryKeyResealing(resealed: 0, notResealed: [])
        }

        func dismissRecoveryKeyOffer() async throws {}
    }

    func tpmModel(_ keys: TPMKeys) -> LibraryModel {
        let model = LibraryModel(
            service: service, jobs: jobs, reconnections: reconnections, ssh: ssh.setup(), timing: Self.modelTiming,
            activation: activation.activation, tpm: keys)
        model.isShown = true
        return model
    }

    // Use Recovery Key… asks in the library's sheet, and Give It a New TPM… waits for the view's confirmation.
    @Test func aTPMActionAsksBeforeItSends() async throws {
        _ = try await machine("win")
        let keys = TPMKeys()
        let model = tpmModel(keys)
        let running = try await run(model)
        let entry = try #require(item(model, "win"))

        _ = await model.perform(.authorize(machine: "win", .recoveryKey))
        #expect(model.recoveryKeyRequest == entry.id)
        model.recoveryKeyRequestTaken()
        #expect(model.recoveryKeyRequest == nil)
        _ = await model.perform(.authorize(machine: "win", .newTPM))
        #expect(keys.calls.withLock(\.self).isEmpty && model.recoveryKeyRequest == nil)
        running.cancel()
    }

    @Test func aNewTPMIsAskedForByTheMachinesIdentifier() async throws {
        _ = try await machine("win")
        let keys = TPMKeys()
        let model = tpmModel(keys)
        let running = try await run(model)
        let entry = try #require(item(model, "win"))

        #expect(await model.authorizeTPM(entry, with: .newTPM) == nil)
        #expect(
            keys.calls.withLock(\.self) == [
                TPMKeys.Call(machine: entry.id.description, authorization: .newTPM, recoveryKey: nil)
            ])
        running.cancel()
    }

    @Test func aNewTPMThatOsmatesdTookIsNoFailureWhenTheListingAfterItFails() async throws {
        _ = try await machine("win")
        let keys = TPMKeys()
        let model = tpmModel(keys)
        let running = try await run(model)
        let entry = try #require(item(model, "win"))

        let listings = service.calls("library")
        service.interrupt(with: TestFailure())
        #expect(await model.authorizeTPM(entry, with: .newTPM) == nil)
        #expect(keys.calls.withLock(\.self).map(\.authorization) == [.newTPM])
        #expect(service.calls("library") > listings)
        service.restart(as: supervisor)
        running.cancel()
    }

    // The sheet sends only a key whose checksum holds, its 32 bytes, as the command line does, and says text isn't a
    // key only once it is used, until it is edited; a key osmatesd refuses stays typed for another try.
    @Test func theSheetSendsTheKeysBytesOnceItIsAKey() async throws {
        _ = try await machine("win")
        let secret = RecoveryKey.makeSecret()
        let refusing = TPMKeys(failing: .recoveryKeyRefused(machine: "win"))
        let keys = TPMKeys()
        for (keys, refused) in [(refusing, true), (keys, false)] {
            let model = tpmModel(keys)
            let running = try await run(model)
            let entry = try #require(item(model, "win"))
            let sheet = TPMRecoveryKeyModel(machine: "win") {
                await model.authorizeTPM(entry, with: .recoveryKey, recoveryKey: $0)
            }

            #expect(await sheet.use() == false && !sheet.isNotAKey)
            sheet.typed = String(RecoveryKey.text(of: secret).dropLast())
            #expect(!sheet.isNotAKey && !sheet.isKey)
            #expect(await sheet.use() == false && keys.calls.withLock(\.self).isEmpty)
            #expect(sheet.isNotAKey)
            sheet.typed += "Q"
            #expect(!sheet.isNotAKey)

            sheet.typed = RecoveryKey.text(of: secret).lowercased()
            #expect(sheet.isKey && !sheet.isNotAKey)
            #expect(await sheet.use() == !refused)
            #expect(keys.calls.withLock(\.self).map(\.recoveryKey) == [secret])
            #expect(sheet.typed.isEmpty == !refused)
            #expect((sheet.failure as? ServiceError) == (refused ? .recoveryKeyRefused(machine: "win") : nil))
            sheet.close()
            #expect(sheet.typed.isEmpty && sheet.failure == nil)
            running.cancel()
        }
    }
}
