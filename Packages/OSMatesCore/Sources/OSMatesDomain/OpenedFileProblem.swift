import Foundation

// Why a file opened with OSMates or dropped on it starts nothing; the app is its only surface (ADR-0122).
public enum OpenedFileProblem: Codable, Hashable, Sendable {
    case notInstallationFile
    case notWindowsMedia
    // An ISO without Windows whose firmware would find no arm64 loader, with the reading's words (ADR-0204).
    case notBootableISO(DiskImageProblem)
    case wrongKind(InstallationFileKind)

    public func explanation(file: String) -> Explanation {
        Explanation(.openedFile(self, file: file))
    }

    func explanation(file: String, in words: Wording) -> Explanation {
        switch self {
        case .notInstallationFile:
            words.explanation(
                problem: "\(file) is neither an ISO image nor an IPSW file.",
                suggestion:
                    """
                    Drop Microsoft's ISO image of Windows 11 for Arm or an IPSW file of macOS, or choose a \
                    system from the list.
                    """,
                kind: .wrongInput)
        case .notWindowsMedia:
            words.explanation(
                problem: "\(file) is not an ISO image of Windows: OSMates finds no Windows Setup in it.",
                suggestion:
                    """
                    OSMates installs only Windows 11 for Arm from an ISO image. For Linux, choose an arm64 ISO \
                    with Disk Image or ISO, or choose a distribution from the list.
                    """,
                kind: .wrongInput)
        case .notBootableISO(let reason):
            words.explanation(
                problem:
                    "\(file) holds no Windows Setup, and a Linux machine would not start from it: \(reason.description(in: words))",
                suggestion:
                    "Download your distribution's ISO for arm64 (aarch64), or choose a distribution from the list.",
                kind: .wrongInput)
        case .wrongKind(let kind):
            words.explanation(
                problem: Self.notThat(file, kind), suggestion: Self.source(of: kind), kind: .wrongInput)
        }
    }

    private static func notThat(_ file: String, _ kind: InstallationFileKind) -> String.LocalizationValue {
        switch kind {
        case .iso: "\(file) is not an ISO image."
        case .ipsw: "\(file) is not an IPSW file."
        case .diskImage: "\(file) is not a disk image."
        case .machine: "\(file) is not a machine's folder or disk."
        case .androidImage: "\(file) is not a zip archive."
        }
    }

    private static func source(of kind: InstallationFileKind) -> String.LocalizationValue {
        switch kind {
        case .iso: "Windows installs from Microsoft's ISO image of Windows 11 for Arm."
        case .ipsw: "macOS installs from an IPSW file."
        case .diskImage: "A Linux disk image is a qcow2, RAW or ASIF file."
        case .androidImage: "Android starts from the zip of a public Android build."
        case .machine: "From Another App takes the machine's folder or one of its disk files."
        }
    }
}
