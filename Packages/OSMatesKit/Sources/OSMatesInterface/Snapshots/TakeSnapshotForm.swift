import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// What the library's and the machine window's Take Snapshot share: a name, the date and time by default, and memory
// where the machine has it (ADR-0048, ADR-0079).
public struct TakeSnapshotForm: View {
    @Binding private var name: String
    @Binding private var includesMemory: Bool
    private let machine: String
    private let condition: MachineCondition
    private let memorySize: UInt64?
    private let isNameTaken: Bool

    public init(
        name: Binding<String>, includesMemory: Binding<Bool>, machine: String, condition: MachineCondition,
        memorySize: UInt64? = nil, isNameTaken: Bool = false
    ) {
        _name = name
        _includesMemory = includesMemory
        self.machine = machine
        self.condition = condition
        self.memorySize = memorySize
        self.isNameTaken = isNameTaken
    }

    public var body: some View {
        let memory = MachineActions(condition).snapshotMemory
        PageTitle(
            title: String(localized: "Take a Snapshot", bundle: .module),
            lead: Self.note(
                memory: memory, includesMemory: includesMemory, condition: condition, machine: machine),
            font: .title2)
        Form {
            LabeledContent {
                ValueStack {
                    TextField(
                        text: $name, prompt: Text("Date and time", bundle: .module),
                        label: { Text("Name", bundle: .module) }
                    )
                    .labelsHidden()
                    if isNameTaken {
                        ProblemLabel(
                            String(
                                localized: "Another snapshot of “\(machine)” has this name.", bundle: .module),
                            severity: .error)
                    }
                    Toggle(isOn: memory.canInclude ? $includesMemory : .constant(false)) {
                        if let memorySize, memory.canInclude {
                            Text("Include memory, \(Formats.size(memorySize))", bundle: .module)
                        } else {
                            Text("Include memory", bundle: .module)
                        }
                    }
                    .disabled(!memory.canInclude)
                }
            } label: {
                Text("Name", bundle: .module)
            }
        }
        .dialogForm()
    }

    // What reverting to the snapshot will do, which depends on what it saves.
    nonisolated static func note(
        memory: MachineActions.SnapshotMemory, includesMemory: Bool, condition: MachineCondition, machine: String
    ) -> String {
        guard memory.canInclude else {
            return String(localized: "“\(machine)” is off, so only its disks are saved.", bundle: .module)
        }
        if includesMemory {
            return String(localized: "You can return “\(machine)” to this moment, with its apps open.", bundle: .module)
        }
        if condition.phase == .suspended {
            return String(
                localized:
                    "The memory “\(machine)” saved is left out. Reverting to the snapshot starts it again from its disks.",
                bundle: .module)
        }
        if condition.isPausedByThePerson {
            return String(
                localized:
                    "“\(machine)” is paused and can’t write what it holds, so its disks are saved as after a power cut.",
                bundle: .module)
        }
        return String(
            localized:
                "“\(machine)” writes what it holds to its disks first. Reverting to the snapshot starts it again.",
            bundle: .module)
    }
}
