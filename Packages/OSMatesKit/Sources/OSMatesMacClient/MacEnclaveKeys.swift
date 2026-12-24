import CryptoKit
import Foundation
import LocalAuthentication
import OSMatesApplication
import OSMatesDomain
import OSMatesMobileApplication
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesRemoteProtocol
import Security

// What the app signs with, in this Mac's Secure Enclave. osmatesd keeps the keys, and osmates-remoted has the one of the
// connection, so `tls` and a pairing have none here.
public struct MacEnclaveKeys: OSMatesMobileDevice.DeviceKeys {
    private let macs: any KnownMacService
    // Beside Touch ID or the password, for a request that has no words of its own.
    private let reason: String

    public init(macs: any KnownMacService, reason: String) {
        self.macs = macs
        self.reason = reason
    }

    public func tls() async throws(KeyFailure) -> TLSIdentity { throw .unavailable }
    public func sealingKey() async throws(KeyFailure) -> any SealingKey { throw .unavailable }
    public func terminalKey() async throws(KeyFailure) -> TerminalKey { throw .unavailable }
    public func forPairing(isFirst: Bool) async throws(KeyFailure) -> DeviceKeySet { throw .unavailable }

    public func answerKey() async throws(KeyFailure) -> SigningKey {
        let key = try await kept().answer
        return SigningKey(publicKey: try Self.publicKey(key)) { message in
            do {
                return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: key.wrapped)
                    .signature(for: message).rawRepresentation
            } catch {
                throw KeyFailure.unavailable
            }
        }
    }

    public func confirmationKey() async throws(KeyFailure) -> SigningKey? {
        guard let key = try await kept().confirmation else { return nil }
        return SigningKey(publicKey: try Self.publicKey(key)) { [reason] message in
            let context = LAContext()
            guard
                let access = SecAccessControlCreateWithFlags(
                    nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], nil)
            else { throw KeyFailure.unavailable }
            // Asks first, so that a person who cancels isn't taken for a key that doesn't work.
            do {
                _ = try await context.evaluateAccessControl(
                    access, operation: .useKeySign,
                    localizedReason: Confirming.reason.isEmpty ? reason : Confirming.reason)
            } catch {
                throw KeyFailure(asking: error)
            }
            do {
                return try SecureEnclave.P256.Signing.PrivateKey(
                    dataRepresentation: key.wrapped, authenticationContext: context
                ).signature(for: message).rawRepresentation
            } catch {
                throw KeyFailure.unavailable
            }
        }
    }

    private func kept() async throws(KeyFailure) -> MacDeviceKeys {
        do { return try await macs.macDeviceKeys() } catch { throw .lost }
    }

    private static func publicKey(_ key: MacDeviceKeys.Key) throws(KeyFailure) -> P256.Signing.PublicKey {
        do { return try P256.Signing.PublicKey(x963Representation: key.publicKey) } catch { throw .unavailable }
    }
}
