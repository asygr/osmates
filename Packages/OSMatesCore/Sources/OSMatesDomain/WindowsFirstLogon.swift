import Foundation

// The first logon's steps, by the name a failed one leaves in the record, which holds Setup's shutdown back (ADR-0072).
public enum WindowsFirstLogonStep: String, Codable, CaseIterable, Hashable, Sendable {
    case bootManager = "boot-manager"
    case power
    case password
    // The set's drivers by their folders, and one without a case of its own.
    case viogpudo
    case netkvm
    case viofs
    case driver
    case winFsp = "winfsp"
    case sharesProgram = "virtiofs"
    case sharesService = "shares-service"
    case agent
    case display
    case keyboards
    case region
    case secureBoot = "secure-boot"
    case edition

    func failure(in words: Wording) -> String {
        switch self {
        case .bootManager:
            words("Windows' first logon could not set the boot manager's options, so Setup did not finish.")
        case .power:
            words("Windows' first logon could not set the power options, so Setup did not finish.")
        case .password:
            words("Windows' first logon could not set the account's password never to expire, so Setup did not finish.")
        case .viogpudo:
            words(
                "Windows' first logon could not install viogpudo, the virtio GPU's display driver, so Setup did not finish."
            )
        case .netkvm:
            words("Windows' first logon could not install NetKVM, the network driver, so Setup did not finish.")
        case .viofs:
            words("Windows' first logon could not install viofs, the shared folders' driver, so Setup did not finish.")
        case .driver:
            words("Windows' first logon could not install a virtio driver, so Setup did not finish.")
        case .winFsp:
            words("Windows' first logon could not install WinFsp, so Setup did not finish.")
        case .sharesProgram:
            words("Windows' first logon could not copy virtiofs.exe, so Setup did not finish.")
        case .sharesService:
            words("Windows' first logon could not set up the VirtIO-FS service, so Setup did not finish.")
        case .agent:
            words("Windows' first logon could not install the guest agent, so Setup did not finish.")
        case .display:
            words("Windows' first logon could not show the virtio GPU's display alone, so Setup did not finish.")
        case .keyboards:
            words("Windows' first logon could not set the account's keyboards, so Setup did not finish.")
        case .region:
            words("Windows' first logon could not set the region's format, so Setup did not finish.")
        case .secureBoot:
            words("Windows' first logon could not ask Windows for Secure Boot's servicing, so Setup did not finish.")
        case .edition:
            words("Windows' first logon could not upgrade Windows to the chosen edition, so Setup did not finish.")
        }
    }

    init(driver: WindowsDriver) {
        self = Self(rawValue: driver.folder) ?? .driver
    }

    // pnputil's 259 keeps the driver in the store, msiexec's 1638 keeps another WinFsp; 1641 and 3010 finish later.
    var successes: [Int32] {
        switch self {
        case .viogpudo, .netkvm, .viofs, .driver: [0, 259, 1641, 3010]
        case .winFsp: [0, 1638, 1641, 3010]
        default: [0]
        }
    }
}

public enum WindowsFirstLogon {
    // Setup's folder, which only administrators write.
    public static let record = "C:\\Windows\\Setup\\osmates-first-logon.txt"

    static let shutdown = "cmd.exe /c if not exist \"\(record)\" shutdown.exe /s /t 0"

    static let drives = "D E F G H I J K L M N O P Q R S T U V W X Y Z"

    // The record as LocalSystem reads it through the agent: nothing while every step passed.
    public static let readsTheRecord = GuestCommand(
        [WindowsGuestTool.cmd.path, "/c", "if", "exist", record, "type", record],
        environment: WindowsGuestTool.environment, timeout: .seconds(30), outputLimit: 4096)

    // The first line that names a step; any other line is the guest's and is left out.
    public static func failedStep(in output: Data) -> WindowsFirstLogonStep? {
        String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline).lazy.compactMap {
            WindowsFirstLogonStep(rawValue: $0.trimmingCharacters(in: .whitespaces))
        }.first
    }

    // Windows runs every command whatever the one before returned, so each one judges its own exit code.
    static func command(_ command: String, of step: WindowsFirstLogonStep) -> String {
        "cmd.exe /v:on /c (\(command)) & \(recording(step, from: "!errorlevel!"))"
    }

    // Setup gives the disc a drive letter of its own choosing; a file on none of them fails the step.
    static func command(onItsDisc file: String, _ command: String, of step: WindowsFirstLogonStep) -> String {
        "cmd.exe /v:on /c set rc=missing& (for %d in (\(drives)) do @if exist %d:\\\(file) (\(command) & "
            + "set rc=!errorlevel!)) & \(recording(step, from: "!rc!"))"
    }

    private static func recording(_ step: WindowsFirstLogonStep, from code: String) -> String {
        step.successes.map { "if \(code) neq \($0) " }.joined() + "(echo \(step.rawValue))>>\"\(record)\""
    }
}
