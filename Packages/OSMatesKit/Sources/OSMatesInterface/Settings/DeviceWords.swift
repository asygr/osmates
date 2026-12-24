import Foundation
import OSMatesDomain

enum DeviceWords {
    static func symbol(_ kind: PairedDevice.Kind) -> String {
        switch kind {
        case .iPhone: "iphone"
        case .iPad: "ipad"
        case .appleWatch: "applewatch"
        case .mac: "desktopcomputer"
        }
    }

    static func kind(_ kind: PairedDevice.Kind) -> String {
        switch kind {
        case .iPhone: String(localized: "iPhone", bundle: .module)
        case .iPad: String(localized: "iPad", bundle: .module)
        case .appleWatch: String(localized: "Apple Watch", bundle: .module)
        case .mac: String(localized: "Mac", bundle: .module)
        }
    }

    // 123 456, as the device writes it.
    static func grouped(_ digits: String) -> String {
        "\(digits.prefix(3)) \(digits.dropFirst(3))"
    }

    // One fact a line: what it is and runs, and when it was last used.
    static func listed(_ device: PairedDevice) -> String {
        let kind = device.systemVersion.map { "\(kind(device.kind)), \($0)" } ?? kind(device.kind)
        return kind + "\n" + lastUsed(device)
    }

    static func lastUsed(_ device: PairedDevice) -> String {
        device.lastUsedAt.map {
            String(localized: "Last used \($0.formatted(.relative(presentation: .named)))", bundle: .module)
        } ?? String(localized: "Not used yet", bundle: .module)
    }

    // What a removal does. Only an iPhone brings a Watch.
    static func removal(of device: PairedDevice, among devices: [PairedDevice]) -> String {
        devices.contains { $0.owner == device.id }
            ? String(
                localized:
                    "It can’t use this Mac from now on, and neither can its Apple Watch. Add it again to use it.",
                bundle: .module)
            : String(localized: "It can’t use this Mac from now on. Add it again to use it.", bundle: .module)
    }
}
