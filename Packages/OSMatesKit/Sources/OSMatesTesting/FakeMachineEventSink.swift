import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// The events a sink was handed, in order.
public final class FakeMachineEventSink: MachineEventSink {
    private let noted = Mutex<[VirtualMachineEvent]>([])
    // Counts each event once it is kept, for a test that waits for one.
    public let changes = CountWatch()

    public init() {}

    public var events: [VirtualMachineEvent] {
        noted.withLock { $0 }
    }

    public func note(_ event: VirtualMachineEvent) {
        noted.withLock { $0.append(event) }
        changes.add()
    }
}
