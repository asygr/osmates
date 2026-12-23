import CryptoKit
import Foundation
import LocalAuthentication
import OSMatesMobileApplication
import OSMatesMobileDomain
import Security

#if !os(macOS)
    // The device's keys in its Secure Enclave. The keychain holds a reference, which works on this device alone.
    public actor EnclaveKeys: DeviceKeys {
        private enum Name: String {
            case tls, answer, sealing, confirmation

            var tag: Data { Data("com.osmates.device.\(rawValue)".utf8) }
        }

        private var identity: TLSIdentity?

        // Beside Touch ID or the passcode, for a request that has no words of its own.
        private let reason: String

        public init(reason: String) {
            self.reason = reason
        }

        public func tls() async throws(KeyFailure) -> TLSIdentity { try tls(makes: false) }

        public func confirmationKey() async throws(KeyFailure) -> ConfirmationKey? {
            let key: SecKey
            do throws(KeyFailure) {
                key = try self.key(.confirmation, makes: false)
            } catch {
                guard error != .lost else { return nil }
                throw error
            }
            guard let point = try SecKeyCopyPublicKey(key)?.point(),
                let publicKey = try? P256.Signing.PublicKey(x963Representation: point)
            else { throw .unavailable }
            return ConfirmationKey(publicKey: publicKey) { [reason] message in
                try await Self.confirm(message, reason: Confirming.reason.isEmpty ? reason : Confirming.reason)
            }
        }

        // Asks first, so that a person who cancels isn't taken for a key that can't be used. The signature then asks no more.
        private static func confirm(_ message: Data, reason: String) async throws -> Data {
            let context = LAContext()
            let access = try access(to: .confirmation)
            do {
                _ = try await context.evaluateAccessControl(access, operation: .useKeySign, localizedReason: reason)
            } catch {
                throw KeyFailure(asking: error)
            }
            let key = try find(.confirmation, context: context)
            let made = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, message as CFData, nil)
            guard let der = made as Data?, let signature = try? P256.Signing.ECDSASignature(derRepresentation: der)
            else { throw KeyFailure.unavailable }
            return signature.rawRepresentation
        }

        public func forPairing(isFirst: Bool) async throws(KeyFailure) -> DeviceKeySet {
            let tls = try tls(makes: isFirst)
            let answer = try publicPoint(.answer, makes: isFirst)
            let sealing = try publicPoint(.sealing, makes: isFirst)
            guard let answer = try? P256.Signing.PublicKey(x963Representation: answer),
                let sealing = try? P256.KeyAgreement.PublicKey(x963Representation: sealing)
            else { throw .unavailable }
            // Can't be made without a passcode.
            let confirmation = try? publicPoint(.confirmation, makes: true)
            return DeviceKeySet(
                tls: tls, answer: answer, sealing: sealing,
                confirmation: confirmation.flatMap { try? P256.Signing.PublicKey(x963Representation: $0) })
        }

        private func tls(makes: Bool) throws(KeyFailure) -> TLSIdentity {
            if let identity { return identity }
            let made = try TLSIdentity(key: key(.tls, makes: makes))
            identity = made
            return made
        }

        private func publicPoint(_ name: Name, makes: Bool) throws(KeyFailure) -> Data {
            guard let key = SecKeyCopyPublicKey(try key(name, makes: makes)) else { throw .unavailable }
            return try key.point()
        }

        private func key(_ name: Name, makes: Bool) throws(KeyFailure) -> SecKey {
            do throws(KeyFailure) {
                return try Self.find(name)
            } catch {
                guard error == .lost, makes else { throw error }
                return try make(name)
            }
        }

        private static func find(_ name: Name, context: LAContext? = nil) throws(KeyFailure) -> SecKey {
            var query: [CFString: Any] = [
                kSecClass: kSecClassKey, kSecAttrApplicationTag: name.tag,
                kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrTokenID: kSecAttrTokenIDSecureEnclave,
                kSecReturnRef: true, kSecMatchLimit: kSecMatchLimitAll,
            ]
            if let context { query[kSecUseAuthenticationContext] = context }
            var found: CFTypeRef?
            switch SecItemCopyMatching(query as CFDictionary, &found) {
            case errSecSuccess:
                guard let key = (found as? [SecKey])?.first else { throw .unavailable }
                return key
            case errSecItemNotFound: throw .lost
            case errSecInteractionNotAllowed: throw .locked
            default: throw .unavailable
            }
        }

        private static func access(to name: Name) throws(KeyFailure) -> SecAccessControl {
            let isConfirmation = name == .confirmation
            guard
                let access = SecAccessControlCreateWithFlags(
                    nil,
                    isConfirmation
                        ? kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
                        : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                    isConfirmation ? [.privateKeyUsage, .userPresence] : .privateKeyUsage, nil)
            else { throw .unavailable }
            return access
        }

        private func make(_ name: Name) throws(KeyFailure) -> SecKey {
            let access = try Self.access(to: name)
            let attributes: [CFString: Any] = [
                kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256,
                kSecAttrTokenID: kSecAttrTokenIDSecureEnclave,
                kSecPrivateKeyAttrs: [
                    kSecAttrIsPermanent: true, kSecAttrApplicationTag: name.tag, kSecAttrAccessControl: access,
                ] as [CFString: Any],
            ]
            guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil) else { throw .unavailable }
            return key
        }
    }
#endif
