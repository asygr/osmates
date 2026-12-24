import Foundation
import OSMatesDomain

// A job as it stands, with the machine it is about.
public struct JobChange: Hashable, Sendable {
    public var status: JobStatus
    public var machine: VirtualMachineID?
    // It brings a machine to this Mac.
    public var arrives: Bool

    public init(_ status: JobStatus, machine: VirtualMachineID?, arrives: Bool = false) {
        self.status = status
        self.machine = machine
        self.arrives = arrives
    }
}
