import Foundation
import LocalAuthentication
import OSMatesMobileDomain
import Security

// Face ID, Touch ID, Optic ID or the passcode of this device.
public enum DeviceOwner {
    // Without a passcode nothing can say that the person is there.
    public static var hasPasscode: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }

    public static func confirm(_ reason: String) async throws(KeyFailure) {
        do {
            _ = try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            throw KeyFailure(asking: error)
        }
    }
}

extension KeyFailure {
    init(asking error: any Error) {
        switch (error as? LAError)?.code {
        // iOS already told the person about each try that failed.
        case .userCancel, .systemCancel, .appCancel, .authenticationFailed: self = .cancelled
        default: self = .unavailable
        }
    }
}
