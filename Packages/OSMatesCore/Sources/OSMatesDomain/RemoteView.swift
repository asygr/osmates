import Foundation

// Why a view of a machine shows no live picture, or could not open: a code, never the guest's text (ADR-0174).
public enum RemoteViewReason: String, Codable, Hashable, Sendable, CaseIterable {
    // Opening refuses with these three.
    case notRunning, noDisplay, tooManyViews
    // The worker's, while the guest's agent can't capture yet.
    case agentNotUp, agentTooOld
    // The worker's, when the view's encoder session failed or didn't come in time.
    case encoderUnavailable
    // A source in the guest says these in `held`.
    case displayAsleep, captureSuspended, screenRecordingNotAllowed, loginWindow, locked, loginScreen, nobodySignedIn
    case consent, consentRefused, unsupportedFormat, displayTooLarge, captureFailed, waylandUnsupported

    // One byte on the capture connection and on the view's wire; the guest's agent keeps the same table.
    public var code: UInt8 {
        switch self {
        case .displayAsleep: 1
        case .captureSuspended: 2
        case .screenRecordingNotAllowed: 3
        case .loginWindow: 5
        case .locked: 6
        case .loginScreen: 7
        case .nobodySignedIn: 8
        case .consent: 13
        case .consentRefused: 14
        case .unsupportedFormat: 17
        case .displayTooLarge: 18
        case .captureFailed: 19
        case .noDisplay: 20
        case .waylandUnsupported: 21
        case .notRunning: 64
        case .agentNotUp: 65
        case .agentTooOld: 66
        case .tooManyViews: 67
        case .encoderUnavailable: 68
        }
    }

    public init?(code: UInt8) {
        guard let reason = Self.allCases.first(where: { $0.code == code }) else { return nil }
        self = reason
    }

    // What a guest may say; the others are the host's own.
    public var isGuests: Bool { code < 64 }

    // A view held for it resumes by itself, or once the person acts in the guest; the others need a change there.
    public var isTemporary: Bool {
        switch self {
        case .notRunning, .tooManyViews, .agentNotUp, .agentTooOld, .displayAsleep, .captureSuspended,
            .screenRecordingNotAllowed, .loginWindow, .locked, .loginScreen, .nobodySignedIn, .consent, .captureFailed:
            true
        case .noDisplay, .consentRefused, .unsupportedFormat, .displayTooLarge, .waylandUnsupported,
            .encoderUnavailable:
            false
        }
    }
}

// Why a view ended, for the trail.
public enum RemoteViewEnd: String, Codable, Hashable, Sendable, CaseIterable {
    // The viewer closed it.
    case closed
    case machineStopped
    // The viewer sent input past the worker's bounds.
    case inputOverflow
    // Input waited past its 10 seconds.
    case inputStalled
    // A message the screen's protocol doesn't take.
    case malformed
}

// A size in pixels a view names: a display's, a guest's mode or an encoded stream's.
public struct ViewPixels: Codable, Hashable, Sendable, CustomStringConvertible {
    public var width: Int
    public var height: Int

    public static let sides = 64...8192

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var isWithinBounds: Bool { Self.sides.contains(width) && Self.sides.contains(height) }
    public var count: Int { width * height }
    public var description: String { "\(width) x \(height)" }
}

// A view osmatesd opened for a device: its socket goes with the reply (ADR-0174 point 1).
public struct RemoteViewOpened: Codable, Hashable, Sendable {
    public var view: UUID

    public init(view: UUID) {
        self.view = view
    }
}

// For this Mac's app alone: no listing, tool or schema of an agent's says who views (ADR-0174).
public struct RemoteViewers: Codable, Hashable, Sendable {
    public struct Viewed: Codable, Hashable, Sendable {
        public var machine: VirtualMachineID
        // Once per view, in the order the views opened.
        public var devices: [DeviceReference]

        public init(machine: VirtualMachineID, devices: [DeviceReference]) {
            self.machine = machine
            self.devices = devices
        }
    }

    public var machines: [Viewed]
    public var sequence: UInt64

    public init(machines: [Viewed] = [], sequence: UInt64 = 0) {
        self.machines = machines
        self.sequence = sequence
    }

    public func devices(of machine: VirtualMachineID) -> [DeviceReference] {
        machines.first { $0.machine == machine }?.devices ?? []
    }
}
