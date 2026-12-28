import Foundation

// The three disks of an Android machine, in the bundle's own names, so that a snapshot, a clone, a copy and roaming take
// them as they take any other: the person's data is the root disk, and the engine gives the guest its image first, then
// the settings the host writes at each cold start (ADR-0296).
extension MachineBundle {
    public static let androidSystemDisk = dataDiskName(2)
    public static let androidInstanceDisk = dataDiskName(3)
    // Whatever the settings on it.
    public static let androidInstanceSize: UInt64 = 6 << 20
    // The bootloader and its variables, each a bank of the machine's flash.
    public static let androidFlashSize: UInt64 = 64 << 20

    public var androidSystemDisk: URL { url.appending(path: Self.androidSystemDisk) }
    public var androidInstanceDisk: URL { url.appending(path: Self.androidInstanceDisk) }
}

extension DataDisk {
    public static func android(systemSize: UInt64, image: AndroidImage) -> [DataDisk] {
        [
            DataDisk(
                file: MachineBundle.androidSystemDisk, size: systemSize,
                from: "Android \(image.version), build \(image.build)"),
            DataDisk(file: MachineBundle.androidInstanceDisk, size: MachineBundle.androidInstanceSize, from: "OSMates"),
        ]
    }
}

// Why an image does not update a machine: its data would meet an older Android, which can't read it.
public enum AndroidUpdateProblem: Codable, Hashable, Sendable {
    case notAndroid
    case running
    case updating
    case sameBuild(String)
    case olderVersion(String, than: String)
    case olderSecurityPatch(String, than: String)
    case olderBuild(String, than: String)

    public init?(from current: AndroidImage, to image: AndroidImage) {
        if image.build == current.build {
            self = .sameBuild(image.build)
        } else if (Int(image.version) ?? 0) < (Int(current.version) ?? 0) {
            self = .olderVersion(image.version, than: current.version)
        } else if image.securityPatch < current.securityPatch {
            self = .olderSecurityPatch(image.securityPatch, than: current.securityPatch)
        } else if image.version == current.version, image.securityPatch == current.securityPatch,
            let number = Self.number(ofBuild: image.build), let own = Self.number(ofBuild: current.build), number < own
        {
            self = .olderBuild(image.build, than: current.build)
        } else {
            return nil
        }
    }

    // Google counts its builds up. A build someone made themselves has a name of another form, which orders nothing.
    private static func number(ofBuild build: String) -> UInt64? {
        build.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) } ? UInt64(build) : nil
    }

    public func explanation(machine: String, in words: Wording = .english) -> Explanation {
        switch self {
        case .notAndroid:
            words.explanation(
                problem: "\(machine) does not run Android from a public build.",
                suggestion: "Only an Android machine is updated from a zip.", kind: .wrongInput)
        case .running:
            words.explanation(
                problem: "\(machine) is on, and its Android is replaced while it is off.",
                suggestion: "Shut it down, then update it again.", actions: [.shutDown(machine: machine)],
                kind: .temporary)
        case .updating:
            words.explanation(
                problem: "OSMates is updating the Android of \(machine).", suggestion: "Wait until it ends.",
                kind: .temporary)
        case .sameBuild(let build):
            words.explanation(
                problem: "\(machine) already runs Android build \(build).",
                suggestion: "Choose the zip of a newer build.",
                actions: [.openPage(.androidBuilds)], kind: .wrongInput)
        case .olderVersion(let version, let current):
            words.explanation(
                problem: "The file holds Android \(version), and \(machine) runs Android \(current).",
                suggestion: "Choose the zip of a newer build. An older Android can't open this machine's data.",
                actions: [.openPage(.androidBuilds)], kind: .wrongInput)
        case .olderSecurityPatch(let patch, let current):
            words.explanation(
                problem: "The file's security patch is \(patch), and \(machine) has \(current).",
                suggestion: "Choose the zip of a newer build. An older Android can't open this machine's data.",
                actions: [.openPage(.androidBuilds)], kind: .wrongInput)
        case .olderBuild(let build, let current):
            words.explanation(
                problem: "The file holds Android build \(build), and \(machine) runs the newer build \(current).",
                suggestion: """
                    Choose the zip of a newer build. To go back after an update, revert to the snapshot from before it.
                    """,
                actions: [.openPage(.androidBuilds)], kind: .wrongInput)
        }
    }
}

extension MachineConfiguration {
    // The image its system disk holds, after an update, a revert or a clone of a snapshot.
    public mutating func takeAndroid(_ system: ImageSource) {
        guard let image = system.android, let size = system.virtualSize else { return }
        source = system
        guard dataDisks?.isEmpty == false else { return }
        dataDisks?.replaceSubrange(0..<1, with: DataDisk.android(systemSize: size, image: image).prefix(1))
    }
}
