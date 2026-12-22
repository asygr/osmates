import Foundation
import OSMatesApplication
import OSMatesDomain

// A Windows machine whose TPM key this Mac can't open, or whose TPM state went, let start here as `osmates vm
// authorize` does it (ADR-0260 point 16).
extension LibraryModel {
    // Only osmatesd's answer fails it: once a new TPM is taken, which can't be undone, a failed listing isn't a failure.
    public func authorizeTPM(_ item: LibraryEntry, with authorization: TPMAuthorization, recoveryKey: Data? = nil)
        async -> (any Error)?
    {
        guard let tpm else { return nil }
        do {
            try await tpm.authorizeTPM(of: item.id.description, with: authorization, recoveryKey: recoveryKey)
        } catch {
            return error
        }
        tpmRefusals[item.id] = nil
        try? await reloadListing()
        return nil
    }

    public func recoveryKeyRequestTaken() {
        recoveryKeyRequest = nil
    }
}
