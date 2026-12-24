import Foundation

// What an engine's attach of a device failed with, worded for the device's name (ADR-0191).
public enum USBAttachFailure: Error, Hashable, Sendable, Codable, Worded {
    // Another machine or app has the device.
    case inUse
    // The device left, or macOS took it back, before it went in.
    case gone
    // macOS has the device in a state it cannot be handed over in, as while it resets.
    case notReady
    // The machine already has it.
    case alreadyAttached
    case machineNotRunning
    case machineStopping
    case machineStoppingOrSaving
    case portsFull(Int, superSpeed: Bool)
    // The framework refused it, with its own reason.
    case refused(String)

    public func description(in words: Wording) -> String { reason(in: words) }

    public func reason(in words: Wording) -> String {
        switch self {
        case .inUse: words("another machine or app is using it: detach it there, or quit that app, first")
        case .gone: words("it was unplugged, or macOS took it back, before it went in")
        case .notReady: words("macOS has it in a state it cannot be handed over in: unplug it and plug it in again")
        case .alreadyAttached: words("the machine has it already")
        case .machineNotRunning: words("the machine is not running")
        case .machineStopping: words("the machine is stopping")
        case .machineStoppingOrSaving: words("the machine is stopping or saving its memory")
        case .portsFull(let count, superSpeed: true):
            words("each of the machine's \(count) USB 3 ports for the Mac's devices has one: detach one first")
        case .portsFull(let count, superSpeed: false):
            words("each of the machine's \(count) USB 2 ports for the Mac's devices has one: detach one first")
        case .refused(let reason): reason
        }
    }
}

extension USBAttachFailure: EncodedCases {
    public enum EncodedCase: String, CaseIterable, Hashable, Sendable {
        case inUse, gone, notReady, alreadyAttached, machineNotRunning, machineStopping, machineStoppingOrSaving,
            portsFull, refused
    }

    public var encodedCase: EncodedCase {
        switch self {
        case .inUse: .inUse
        case .gone: .gone
        case .notReady: .notReady
        case .alreadyAttached: .alreadyAttached
        case .machineNotRunning: .machineNotRunning
        case .machineStopping: .machineStopping
        case .machineStoppingOrSaving: .machineStoppingOrSaving
        case .portsFull: .portsFull
        case .refused: .refused
        }
    }

    public init(from decoder: any Decoder) throws {
        let coded = try CaseDecoder<EncodedCase>(decoder)
        switch coded.name {
        case .inUse: self = .inUse
        case .gone: self = .gone
        case .notReady: self = .notReady
        case .alreadyAttached: self = .alreadyAttached
        case .machineNotRunning: self = .machineNotRunning
        case .machineStopping: self = .machineStopping
        case .machineStoppingOrSaving: self = .machineStoppingOrSaving
        case .portsFull: self = .portsFull(try coded.value("count"), superSpeed: try coded.value("superSpeed"))
        case .refused: self = .refused(try coded.value("reason"))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .inUse, .gone, .notReady, .alreadyAttached, .machineNotRunning, .machineStopping, .machineStoppingOrSaving:
            try CaseEncoder.name(encodedCase, to: encoder)
        case .portsFull(let count, let superSpeed):
            var values = CaseEncoder.values(encodedCase, to: encoder)
            try values.encode(count, "count")
            try values.encode(superSpeed, "superSpeed")
        case .refused(let reason):
            var values = CaseEncoder.values(encodedCase, to: encoder)
            try values.encode(reason, "reason")
        }
    }
}
