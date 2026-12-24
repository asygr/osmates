import CryptoKit
import Foundation
import LocalAuthentication
import OSMatesMobileApplication
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesRemoteProtocol
import Security

#if !os(macOS)
    // The device's keys in its Secure Enclave. The keychain holds a reference, which works on this device alone.
    public actor EnclaveKeys: DeviceKeys {
        private enum Name: String {
            case tls, answer, confirmation

            var tag: Data { Data("com.osmates.device.\(rawValue)".utf8) }
        }

        private var identity: TLSIdentity?
        private let sealing: SealingKeyItem

        // Beside Touch ID or the passcode, for a request that has no words of its own.
        private let reason: String
        // An Apple Watch has no key that proves the person.
        private let confirms: Bool

        // `group` is the app group whose extension opens questions.
        public init(reason: String, group: String?, confirms: Bool = true) {
            self.reason = reason
            self.confirms = confirms
            sealing = SealingKeyItem(group: group)
        }

        public func tls() async throws(KeyFailure) -> TLSIdentity { try tls(makes: false) }

        public func confirmationKey() async throws(KeyFailure) -> SigningKey? {
            guard confirms else { return nil }
            let key: SecKey
            do throws(KeyFailure) {
                key = try self.key(.confirmation, makes: false)
            } catch {
                guard error != .lost else { return nil }
                throw error
            }
            return SigningKey(publicKey: try Self.publicKey(of: key)) { [reason] message in
                try await Self.confirm(message, reason: Confirming.reason.isEmpty ? reason : Confirming.reason)
            }
        }

        public func answerKey() async throws(KeyFailure) -> SigningKey {
            SigningKey(publicKey: try Self.publicKey(of: key(.answer, makes: false))) { message in
                try Self.sign(message, with: Self.find(.answer))
            }
        }

        public func terminalKey() async throws(KeyFailure) -> TerminalKey { try TerminalKeyItem.key() }

        public func sealingKey() async throws(KeyFailure) -> any SealingKey { try sealing.key() }

        private static func publicKey(of key: SecKey) throws(KeyFailure) -> P256.Signing.PublicKey {
            guard let point = try SecKeyCopyPublicKey(key)?.point(),
                let publicKey = try? P256.Signing.PublicKey(x963Representation: point)
            else { throw .unavailable }
            return publicKey
        }

        // The raw 64 bytes.
        private static func sign(_ message: Data, with key: SecKey) throws(KeyFailure) -> Data {
            let made = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, message as CFData, nil)
            guard let der = made as Data?, let signature = try? P256.Signing.ECDSASignature(derRepresentation: der)
            else { throw .unavailable }
            return signature.rawRepresentation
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
            return try sign(message, with: find(.confirmation, context: context))
        }

        public func forPairing(isFirst: Bool) async throws(KeyFailure) -> DeviceKeySet {
            let tls = try tls(makes: isFirst)
            let answer = try Self.publicKey(of: key(.answer, makes: isFirst))
            let sealing = try sealingKey(makes: isFirst).publicKey
            // Can't be made without a passcode.
            let confirmation = confirms ? try? Self.publicKey(of: key(.confirmation, makes: true)) : nil
            return DeviceKeySet(tls: tls, answer: answer, sealing: sealing, confirmation: confirmation)
        }

        private func sealingKey(makes: Bool) throws(KeyFailure) -> any SealingKey {
            do throws(KeyFailure) {
                return try sealing.key()
            } catch {
                guard error == .lost, makes else { throw error }
                return try sealing.make()
            }
        }

        private func tls(makes: Bool) throws(KeyFailure) -> TLSIdentity {
            if let identity { return identity }
            let made = try TLSIdentity(key: key(.tls, makes: makes))
            identity = made
            return made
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

        private static func accessibility(of name: Name) -> CFString {
            switch name {
            case .confirmation: return kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
            case .answer:
                #if os(watchOS)
                    // Off the wrist an Apple Watch locks, and answers nothing.
                    return kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                #else
                    // Don't Allow in a notification works on a locked screen.
                    return kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                #endif
            case .tls: return kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            }
        }

        private static func access(to name: Name) throws(KeyFailure) -> SecAccessControl {
            let isConfirmation = name == .confirmation
            guard
                let access = SecAccessControlCreateWithFlags(
                    nil,
                    accessibility(of: name),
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
