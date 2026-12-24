import Foundation

// A yes the person gives ahead of a question, in Permissions or with `osmates agents allow`. It takes the place of the
// client's grants on the target.
public struct GrantRequest: Codable, Hashable, Sendable {
    // A client's key, a name only one client has, or the path of its executable.
    public var client: String
    public var target: PermissionTarget
    // On a machine: looks at it and changes nothing.
    public var viewOnly: Bool
    // 24 hours or always: only a question names a session.
    public var duration: GrantDuration

    public init(client: String, target: PermissionTarget, viewOnly: Bool = false, duration: GrantDuration) {
        self.client = client
        self.target = target
        self.viewOnly = viewOnly
        self.duration = duration
    }
}

extension PermissionTarget {
    // As `osmates agents allow` and `revoke` take it.
    public var arguments: [String] {
        let vm = machine.map { ["--vm", $0.description] } ?? []
        return switch self {
        case .newMachines: ["--new-machines"]
        case .machine: vm
        case .folder(let path, .from): ["--copy-from", path]
        case .folder(let path, .into): ["--copy-into", path]
        case .forward(_, let forward): vm + ["--forward", forward.description]
        case .destination(_, let rule): vm + ["--destination", rule.description]
        case .usb(_, let device):
            vm + ["--usb", device.hexID] + (device.serial.map { ["--serial", $0] } ?? [])
        case .deletion: vm + ["--delete"]
        }
    }
}
