import Foundation

// What a clone of a machine with a TPM gets, asked each time with no default (ADR-0260 point 17): a copy of its
// source's TPM, sealed again with the clone's own key, or a new TPM.
public enum TPMChoice: String, Codable, Hashable, Sendable, CaseIterable {
    case copy
    case replace
}

// How `vm authorize` lets a machine's TPM start on this Mac (ADR-0260 point 16): the recovery key that covers it adds
// this Mac to its key protector, or the machine gets a new TPM.
public enum TPMAuthorization: String, Codable, Hashable, Sendable, CaseIterable {
    case recoveryKey
    case newTPM
}
