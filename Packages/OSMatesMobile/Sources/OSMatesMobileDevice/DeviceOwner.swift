import Foundation
import LocalAuthentication
import OSMatesMobileDomain
import Security

// Face ID, Touch ID, Optic ID or the passcode of this device.
public enum DeviceOwner {
    // Without a passcode nothing can say that the person is there.
    public static var hasPasscode: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }

    public enum Proof: Hashable, Sendable { case faceID, touchID, opticID, passcode }

    // Nil without a passcode.
    public static var proof: Proof? {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return nil }
        #if os(watchOS)
            return .passcode
        #else
            guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else {
                return .passcode
            }
            return switch context.biometryType {
            case .faceID: .faceID
            case .touchID: .touchID
            case .opticID: .opticID
            default: .passcode
            }
        #endif
    }

    public static func confirm(_ reason: String) async throws(KeyFailure) {
        do {
            _ = try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            throw KeyFailure(asking: error)
        }
    }
}

extension KeyFailure {
    public init(asking error: any Error) {
        switch (error as? LAError)?.code {
        // The system already told the person about each try that failed.
        case .userCancel, .systemCancel, .appCancel, .authenticationFailed: self = .cancelled
        default: self = .unavailable
        }
    }
}
