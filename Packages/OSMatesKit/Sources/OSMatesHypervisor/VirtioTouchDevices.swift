import OSMatesDomain

extension GuestOperatingSystem {
    // Whether the machine has virtio touchscreens, a virtio keyboard and virtio sound in place of the USB keyboard,
    // tablet, mouse and audio device (ADR-0295). A new system has to answer here.
    var takesVirtioInputAndSound: Bool {
        switch self {
        case .linux, .macOS, .windows, .freeBSD: false
        case .android: true
        }
    }
}
