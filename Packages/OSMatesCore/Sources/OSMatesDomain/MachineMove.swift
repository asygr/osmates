import Foundation

// A move to another Mac, kept until it ends: in the middle of one the machine is on no Mac.
public struct MachineMove: Codable, Hashable, Sendable {
    public enum Step: String, Codable, Hashable, Sendable, CaseIterable {
        case parking, asking, arriving, takingBack
    }

    public var job: JobID
    public var send: MachineSend
    public var step: Step
    public var createdAt: Date
    // Where the store has it, once it is parked.
    public var store: String?
    public var roamingID: String?
    // The other Mac's job, and the key it was asked under.
    public var arrival: String?
    public var key: UUID
    // Why it goes back.
    public var problem: Explanation?

    public init(job: JobID, send: MachineSend, step: Step = .parking, key: UUID = UUID(), createdAt: Date) {
        self.job = job
        self.send = send
        self.step = step
        self.key = key
        self.createdAt = createdAt
    }
}

// What a Mac asks another to take.
public struct MachineArrival: Codable, Hashable, Sendable {
    // The machine's ID in the store, and the store's own.
    public var machine: String
    public var store: String
    public var volume: String?

    public init(machine: String, store: String, volume: String? = nil) {
        self.machine = machine
        self.store = store
        self.volume = volume
    }
}
