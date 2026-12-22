import Foundation
import OSMatesApplication
import OSMatesDomain

// A Windows machine whose TPM key this Mac can't open, or whose TPM state went, let start here as `osmates vm
// authorize` does it (ADR-0260 point 16).
extension LibraryModel {
    // With the recovery key's 32 bytes, or a new TPM. The failure is the caller's to show.
    public func authorizeTPM(_ item: LibraryEntry, with authorization: TPMAuthorization, recoveryKey: Data? = nil)
        async -> (any Error)?
    {
        guard let tpm else { return nil }
        do {
            try await tpm.authorizeTPM(of: item.id.description, with: authorization, recoveryKey: recoveryKey)
            try await reloadListing()
            return nil
        } catch {
            return error
        }
    }

    public func recoveryKeyRequestTaken() {
        recoveryKeyRequest = nil
    }
}
