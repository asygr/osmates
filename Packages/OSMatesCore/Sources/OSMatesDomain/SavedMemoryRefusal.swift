import Foundation

// A USB host controller on a Linux guest's PCI bus, as its agent finds it: the PCI address and the driver bound to it.
public struct GuestUSBController: Codable, Hashable, Sendable {
    public var address: String
    public var driver: String?

    public init(address: String, driver: String? = nil) {
        self.address = address
        self.driver = driver
    }
}

// Virtualization.framework fails to restore, with "invalid argument", the saved memory of a Linux guest that left a
// USB controller without a driver, and the keyboard and pointer of a display sit on one; so such memory is never saved
// (ADR-0079). Each reason reads after "cannot be saved:", "cannot be suspended:" and "because".
public enum SavedMemoryRefusal: Codable, Hashable, Sendable, Worded {
    case controllersWithoutDriver([String])
    case noControllerSeen
    // Only the guest's agent can tell, and it has not.
    case notToldByAgent
    // Devices of the Mac's go back to it as a run ends, so saved memory cannot hold them (ADR-0191).
    case usbDevicesAttached([String])
    // A Windows guest's GPU with 3D acceleration saves once its agent stopped it (ADR-0248).
    case gpuWithoutAgent
    case gpuWhilePaused
    case gpuNotStopped(String)
    // A Linux run with 3D acceleration, whose GPU nothing in the guest stops.
    case linuxGPU
    // Saved devices without the GPU would come back without it at every restore (ADR-0114).
    case basicDisplay
    // Apple Virtualization's own reason.
    case configuration(String)

    // Nil when the guest drives every controller it has.
    public init?(controllers: [GuestUSBController]) {
        // The addresses come from the guest, so only the PCI form reaches the person (ADR-0093 point 17).
        let undriven = controllers.filter { $0.driver == nil }.map(\.address).filter(Self.isPCIAddress)
        if controllers.isEmpty {
            self = .noControllerSeen
        } else if controllers.contains(where: { $0.driver == nil }) {
            self = .controllersWithoutDriver(undriven)
        } else {
            return nil
        }
    }

    // dddd:bb:dd.f in lowercase hexadecimal, as Linux names a PCI function.
    static func isPCIAddress(_ address: String) -> Bool {
        address.wholeMatch(of: /[0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-7]/) != nil
    }

    public func description(in words: Wording) -> String {
        switch self {
        case .controllersWithoutDriver(let addresses) where addresses.isEmpty:
            words(
                """
                its guest has no driver for the USB controller its keyboard and pointer use, and Apple Virtualization \
                does not load the saved memory of a Linux guest whose USB controller has no driver
                """)
        case .controllersWithoutDriver(let addresses):
            words(
                """
                its guest has no driver for the USB controller its keyboard and pointer use \
                (\(words.list(addresses))), and Apple Virtualization \
                does not load the saved memory of a Linux guest whose USB controller has no driver
                """)
        case .noControllerSeen:
            words(
                """
                its guest sees no USB controller for its keyboard and pointer, and Apple Virtualization does not load \
                the saved memory of a Linux guest whose USB controller has no driver
                """)
        case .notToldByAgent:
            words(
                """
                its guest agent has not told whether the guest drives the USB controller its keyboard and pointer \
                use, and Apple Virtualization \
                does not load the saved memory of a Linux guest whose USB controller has no driver
                """)
        case .usbDevicesAttached(let names):
            words(
                """
                this Mac's USB devices are attached to it (\(words.list(names))), which saved memory cannot hold: \
                detach them first
                """)
        case .gpuWithoutAgent:
            words(
                """
                3D acceleration is on, and its guest agent, which stops the GPU before the save, is not connected
                """)
        case .gpuWhilePaused:
            words(
                """
                3D acceleration is on, and its guest agent cannot stop the GPU while the machine is paused: resume \
                it first
                """)
        case .gpuNotStopped(let reason):
            words("its guest agent did not stop the GPU, whose state is not saved: \(reason)")
        case .linuxGPU:
            words(
                """
                3D acceleration is on, and the GPU's state is not saved; turn 3D acceleration off to save its memory
                """)
        case .basicDisplay: words("it runs on its basic display, without its virtio GPU")
        case .configuration(let reason):
            words("Apple Virtualization cannot save this machine's configuration: \(reason)")
        }
    }
}
