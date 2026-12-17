import OSMatesDomain

// Where osmatesd keeps this Mac's device keys and the recovery recipient that covers its machines (ADR-0260 point 15).
public protocol DeviceKeyStore: Sendable {
    // Made at the first call on this Mac, and bound to its HostIdentity ID.
    func deviceKeys() throws -> DeviceKeys
    func recoveryRecipient() throws -> RecoveryRecipient?
    func setRecoveryRecipient(_ recipient: RecoveryRecipient) throws
}
