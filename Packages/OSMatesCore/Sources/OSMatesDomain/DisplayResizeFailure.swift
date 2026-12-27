import Foundation

// Why a display did not change its size, or waits for its driver to (ADR-0044, ADR-0136).
public enum DisplayResizeFailure: Codable, Hashable, Sendable, Worded {
    // The size asked for later, and those the display kept instead.
    case replaced(width: Int, height: Int)
    case replacedInDevice
    case desktopKeeps(width: Int, height: Int)
    case guestKeeps(width: Int, height: Int)
    case stillShows(width: Int, height: Int, GuestOperatingSystem?)
    // The agent's answer is in the worker's log (ADR-0102).
    case refusedByGuest(GuestOperatingSystem?)
    case outsideAcceleratedGPU(DisplaySpec.Limits)
    case driverSilent
    case driverNotStarted
    case driverWithoutMSIX
    case driverReset

    public func description(in words: Wording) -> String {
        switch self {
        case .replaced(let width, let height):
            words("A later request for \(String(width)) x \(String(height)) replaced it.")
        case .replacedInDevice: words("a later size replaced it")
        case .desktopKeeps(let width, let height):
            words(
                """
                The desktop keeps its \(String(width)) x \(String(height)) mode: the guest did not take the new size.
                """)
        case .guestKeeps(let width, let height):
            words(
                """
                The guest keeps its \(String(width)) x \(String(height)) mode: its system chooses the mode itself.
                """)
        case .stillShows(let width, let height, let system):
            words(
                """
                \(Self.name(system)) set the mode, but the display still shows \(String(width)) x \(String(height)).
                """)
        case .refusedByGuest(let system) where system == .windows || system == nil:
            words("Windows' display/set failed; the worker log has the guest agent's answer")
        case .refusedByGuest(let system):
            words("\(Self.name(system))'s display/set failed; the worker log has the guest agent's answer")
        case .outsideAcceleratedGPU(let limits):
            words("The accelerated GPU's display is \(limits.description(in: words)); ask for another size.")
        case .driverSilent: words("no display driver read it within a second")
        case .driverNotStarted: words("the display driver has not started")
        case .driverWithoutMSIX: words("the display driver does not use MSI-X")
        case .driverReset: words("the driver reset the device")
        }
    }

    private static func name(_ system: GuestOperatingSystem?) -> String {
        switch system {
        case .linux?: "Linux"
        case .macOS?: "macOS"
        case .freeBSD?: "FreeBSD"
        case .android?: "Android"
        case .windows?, nil: "Windows"
        }
    }
}
