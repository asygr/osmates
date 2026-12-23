import Foundation

// config.json's `roaming` (ADR-0260 point 16): the store as this Mac names it, the machine's `roamingID`, and the device
// ID of the machine's Mac. It names this Mac only once `roam enable` or a move here ends, and none while the bundle is
// parked here.
public struct MachineRoaming: Codable, Hashable, Sendable {
    public var store: String
    public var roamingID: String
    public var mac: String?

    public init(store: String, roamingID: String, mac: String?) {
        self.store = store
        self.roamingID = roamingID
        self.mac = mac
    }

    // Parked on a Mac it doesn't name, or on one whose device ID can't be read.
    public func isParked(on device: String?) -> Bool {
        mac == nil || mac != device
    }
}

// Each disk's chunk IDs as the last checkpoint this Mac sent or received has them, kept in the bundle beside the disks
// it describes (ADR-0260 point 18). Chunk IDs are an epoch's, and an index another Mac made, as a copy's from a backup
// brings, describes no disk here. `stamps` are the disks' as that checkpoint had them, where it was of a machine that
// didn't run, or received; an index without them stands for no disk. `changes` names the engine's marks that hold
// every chunk changed since, and `sinceFullRead` counts the checkpoints that read only the chunks marked since a
// checkpoint last read every chunk.
public struct RoamingIndex: Codable, Hashable, Sendable {
    public var device: String
    public var epoch: UInt64
    public var sequence: UInt64
    public var manifest: String
    public var chunkSize: Int
    public var disks: [RoamingManifest.Disk]
    public var stamps: [RoamingDiskStamp]?
    public var changes: UUID?
    public var sinceFullRead: Int

    public init(
        device: String, epoch: UInt64, sequence: UInt64, manifest: String, chunkSize: Int,
        disks: [RoamingManifest.Disk], stamps: [RoamingDiskStamp]? = nil, changes: UUID? = nil, sinceFullRead: Int = 0
    ) {
        self.device = device
        self.epoch = epoch
        self.sequence = sequence
        self.manifest = manifest
        self.chunkSize = chunkSize
        self.disks = disks
        self.stamps = stamps
        self.changes = changes
        self.sinceFullRead = sinceFullRead
    }

    public func disk(_ name: String) -> RoamingManifest.Disk? {
        disks.first { $0.name == name }
    }

    // Its stamps are `stamps`, one for each disk it lists, of the size it has.
    public func isStamped(_ stamps: [RoamingDiskStamp]?) -> Bool {
        guard let stamps, self.stamps == stamps, stamps.count == disks.count else { return false }
        return stamps.allSatisfy { stamp in disk(stamp.name)?.size == stamp.size }
    }
}

// A disk of a bundle as its APFS volume has it (ADR-0260 point 18). Each write and hole punched gives it another
// `generation`, whatever the clock says; a disk mapped shared through a descriptor open to write has none while the
// mapping lasts. A write, a hole, a truncation and a time put back give it another `changed`, which no call chooses.
// A file put in its place, by a revert, a copy or a restore, is another `file`, which APFS never gives two files of a
// volume.
public struct RoamingDiskStamp: Codable, Hashable, Sendable {
    public var name: String
    public var size: UInt64
    public var file: UInt64
    // Nanoseconds since 1970 of the last change to its data, and to its data or its attributes.
    public var modified: Int64
    public var changed: Int64
    public var generation: UInt32

    public init(name: String, size: UInt64, file: UInt64, modified: Int64, changed: Int64, generation: UInt32) {
        self.name = name
        self.size = size
        self.file = file
        self.modified = modified
        self.changed = changed
        self.generation = generation
    }
}

// What a Mac keeps of each machine of a store, outside any bundle (ADR-0260 point 6): the newest pointer it read and
// accepted or wrote and saw answered, the newest manifest's sequence that such a pointer named or a move took, and each
// write it sent that no read has settled.
public struct RoamingMachineState: Codable, Hashable, Sendable {
    public struct Pointer: Codable, Hashable, Sendable {
        public var sequence: UInt64
        public var sha256: String
        public var etag: String
        public var mac: String?
        public var manifest: String
        public var checkpointAt: Date
        // This Mac wrote it.
        public var written: Bool
        // A move here wrote it, and its state hasn't arrived: a bundle that names this Mac is one a backup put back.
        public var arriving: Bool

        public init(
            sequence: UInt64, sha256: String, etag: String, mac: String?, manifest: String, checkpointAt: Date,
            written: Bool = false, arriving: Bool = false
        ) {
            self.sequence = sequence
            self.sha256 = sha256
            self.etag = etag
            self.mac = mac
            self.manifest = manifest
            self.checkpointAt = checkpointAt
            self.written = written
            self.arriving = arriving
        }
    }

    // A conditional write whose answer never came: sent again, with the same condition and body, while the pointer's
    // ETag is still the condition.
    // `ifMatch` is nil for the create of `roam enable`, which writes only where nothing is.
    public struct Unresolved: Codable, Hashable, Sendable {
        public var writeID: String
        public var ifMatch: String?
        public var body: Data
        public var kind: RoamingPointerWrite.Kind

        public init(writeID: String, ifMatch: String?, body: Data, kind: RoamingPointerWrite.Kind) {
            self.writeID = writeID
            self.ifMatch = ifMatch
            self.body = body
            self.kind = kind
        }
    }

    public var roamingID: String
    public var pointer: Pointer?
    // The highest sequence this Mac took from a pointer or a manifest, or began a forced move at, which its next write
    // goes above.
    public var highest: UInt64
    public var manifestSequence: UInt64
    public var unresolved: [Unresolved]
    // A `roam enable` of this Mac's that hasn't ended. It ends with the pointer write of anything else here, a move
    // here included, whose disks aren't the ones it sent.
    public var enabling: Bool
    // After a rollback was answered, the next checkpoint heads every object its manifest names (ADR-0260 point 6).
    public var verifiesObjects: Bool
    // When this Mac's last write that carried `forcedFrom` settled, which a relaunch within two minutes still re-checks
    // after (ADR-0260 point 9 step 6).
    public var forcedWrite: Date?
    // The snapshot of the checkpoint this Mac sends, until its pointer write is kept: one that a stop osmatesd didn't
    // live through left goes at the machine's next checkpoint or disable (ADR-0260 point 9).
    public var sending: UUID?
    // The build whose engine's marks missed a changed chunk of the machine: its checkpoints read every chunk until
    // another build runs (ADR-0260 point 18).
    public var marksMissed: String?
    // The Mac at whose order the machine came here, by its device ID in the store, until it is parked here again.
    public var sentBy: String?

    public init(
        roamingID: String, pointer: Pointer? = nil, highest: UInt64 = 0, manifestSequence: UInt64 = 0,
        unresolved: [Unresolved] = [], enabling: Bool = false, verifiesObjects: Bool = false, forcedWrite: Date? = nil,
        sending: UUID? = nil, marksMissed: String? = nil
    ) {
        self.roamingID = roamingID
        self.pointer = pointer
        self.highest = highest
        self.manifestSequence = manifestSequence
        self.unresolved = unresolved
        self.enabling = enabling
        self.verifiesObjects = verifiesObjects
        self.forcedWrite = forcedWrite
        self.sending = sending
        self.marksMissed = marksMissed
    }

    // The store holds `landed`, which this Mac wrote as `kind`: any but an enable's ends the enable.
    public mutating func wrote(_ landed: Pointer, as kind: RoamingPointerWrite.Kind) {
        pointer = landed
        pointer?.written = true
        pointer?.arriving = kind.isMove
        if kind != .enable {
            enabling = false
        }
        if kind == .park {
            sentBy = nil
        }
    }
}

// Whether the disks of a machine's bundle here are its current ones, by the bundle's `roaming` and this Mac's record
// alone (ADR-0260 point 12, whose table says what each request does in each).
public enum RoamingStanding: String, Hashable, Sendable, CaseIterable {
    // The machine's Mac: the bundle names it, and so does its own last pointer write, whose disks are here.
    case here
    // The machine's disks, which wait parked for a `roam enable` that hasn't ended.
    case enabling
    // A park whose pointer landed and that hasn't ended here: the bundle still names this Mac.
    case parking
    // The pointer names this Mac and the disks here, if any, aren't known to be its checkpoint's: a move here that
    // hasn't ended, or a bundle and a record that a backup put back.
    case arriving
    // Old disks or none, which the next move here starts from: after a park, and for a copy that a backup or
    // Migration Assistant brought.
    case parked
    // The bundle names this Mac, and the pointer went on without it.
    case fork

    public init(_ roaming: MachineRoaming?, record: RoamingMachineState?, me: String) {
        let pointer = record?.pointer
        let isMine = pointer?.mac == me
        let isWritten = pointer?.written == true
        let takes = record?.unresolved.contains { $0.kind.isMove } == true
        if roaming?.mac == me {
            if pointer == nil {
                self = .parked
            } else if isMine {
                self = isWritten && pointer?.arriving == false ? .here : .arriving
            } else {
                self = pointer?.mac == nil && isWritten ? .parking : .fork
            }
        } else if takes {
            self = .arriving
        } else if roaming != nil, record?.enabling == true, pointer == nil || isMine && isWritten {
            self = .enabling
        } else {
            self = isMine ? .arriving : .parked
        }
    }
}

// A roaming machine as `roam status` shows it (ADR-0260 point 22).
public struct RoamingMachineStatus: Codable, Hashable, Sendable {
    public enum Place: String, Codable, Hashable, Sendable, CaseIterable {
        // This Mac is the machine's Mac.
        case thisMac
        case anotherMac
        // Parked in the store: any Mac of it may move it.
        case parked
        // This Mac's copy, which a forced move took the machine from: it starts no more as the roaming machine.
        case fork
        // A move to this Mac whose state hasn't arrived.
        case moving
        // A `roam enable` here that hasn't ended.
        case enabling
        // The store holds no pointer for it.
        case missing

        // Where the machine is, as this Mac last read or wrote its pointer.
        public init(_ standing: RoamingStanding, pointer: RoamingMachineState.Pointer?) {
            switch standing {
            case .here: self = .thisMac
            case .enabling: self = .enabling
            case .parking: self = .parked
            case .arriving: self = .moving
            case .parked, .fork:
                guard let pointer else {
                    self = .missing
                    return
                }
                self = pointer.mac == nil ? .parked : standing == .fork ? .fork : .anotherMac
            }
        }
    }

    public struct Checkpoint: Codable, Hashable, Sendable {
        public var sequence: UInt64
        public var madeAt: Date

        public init(sequence: UInt64, madeAt: Date) {
            self.sequence = sequence
            self.madeAt = madeAt
        }
    }

    public var store: String
    public var roamingID: String
    // Its name in this Mac's library, nil when the library doesn't have it.
    public var machine: String?
    // The name and system its newest checkpoint gives a machine the library doesn't have, where this Mac opens it.
    public var storedName: String?
    public var system: GuestOperatingSystem?
    public var place: Place
    // The device ID of the Mac the pointer names, and its name where this Mac can open the roster's names.
    public var mac: String?
    public var macName: String?
    public var sequence: UInt64?
    public var checkpointAt: Date?
    // The bytes a prefetch holds here for the next move here, nil when it holds none.
    public var prefetched: UInt64?
    public var problem: Explanation?
    // The pointer in the store doesn't verify, as `problem` says, and this is the newest checkpoint that does.
    public var unverified: Checkpoint?

    public init(
        store: String, roamingID: String, machine: String?, storedName: String? = nil,
        system: GuestOperatingSystem? = nil, place: Place, mac: String? = nil, macName: String? = nil,
        sequence: UInt64? = nil, checkpointAt: Date? = nil, prefetched: UInt64? = nil, problem: Explanation? = nil,
        unverified: Checkpoint? = nil
    ) {
        self.store = store
        self.roamingID = roamingID
        self.machine = machine
        self.storedName = storedName
        self.system = system
        self.place = place
        self.mac = mac
        self.macName = macName
        self.sequence = sequence
        self.checkpointAt = checkpointAt
        self.prefetched = prefetched
        self.problem = problem
        self.unverified = unverified
        // Once every other field is set: the next step follows the place.
        self.problem = problem.map(withNextStep)
    }

    // What a person does next where the machine stands, whatever else goes wrong meanwhile (ADR-0260 point 26).
    public var nextStep: RecoveryAction? {
        if place == .enabling { return .roam(machine: name, store: store) }
        return problem?.actions.first { $0.kind == .roam || $0.kind == .moveHere }
    }

    // A problem with the machine offers its own steps, or else the machine's.
    public func withNextStep(_ problem: Explanation) -> Explanation {
        guard problem.actions.isEmpty, let nextStep else { return problem }
        var stepped = problem
        stepped.actions = [nextStep]
        return stepped
    }

    // The library's name, else the checkpoint's, else the roamingID.
    public var name: String {
        machine ?? storedName ?? roamingID
    }

    // What a forced move names: the Mac and the sequence the person is shown, or no Mac when the pointer doesn't
    // verify. Nil for a machine that moves without force or is here, and for one whose `problem` stops any move.
    public var forced: RoamingPointer.Force? {
        guard unverified == nil else { return RoamingPointer.Force(mac: "", sequence: 0) }
        guard problem == nil, place == .anotherMac || place == .fork, let mac, let sequence else { return nil }
        return RoamingPointer.Force(mac: mac, sequence: sequence)
    }

    // What the person confirms before a forced move: the checkpoint it takes and what it loses (ADR-0260 point 11).
    public func forcedQuestion(of name: String) -> String? {
        guard forced != nil else { return nil }
        func at(_ date: Date?) -> String {
            date.map { " of \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
        }
        guard let unverified else {
            return """
                \(name) is on \(macName ?? mac ?? "another Mac"). This Mac takes it as of checkpoint \
                \(sequence ?? 0)\(at(checkpointAt)): what that Mac did since is lost to this copy, and a copy running \
                there goes on until that Mac reads the pointer. Take it?
                """
        }
        let lost =
            switch place {
            case .thisMac, .enabling:
                "what \(name) did here since is lost. Enabling roaming for it again keeps its disks here instead."
            case .anotherMac, .parked, .fork, .moving, .missing:
                """
                what another Mac did since is lost to this copy, and a copy running there goes on until that Mac reads \
                the pointer.
                """
            }
        return """
            Someone may have changed which Mac has \(name): its pointer in \(store) doesn't verify. This Mac takes its \
            newest checkpoint that does, \(unverified.sequence)\(at(unverified.madeAt)): \(lost) Take it?
            """
    }

    // What deleting the machine here leaves in the store, where its disks are the machine's: a store that still names
    // this Mac, so another Mac takes it only by force, or what a first checkpoint sent. Parking it or stopping roaming
    // first takes it out (ADR-0260 point 23).
    public var deleteNote: String? {
        switch place {
        case .thisMac:
            "\(store) still names this Mac as the one that has \(name), so other Macs of the store could take it only "
                + "by force."
        case .enabling: "\(name)'s first checkpoint to \(store) hasn't ended, and the store keeps what it sent."
        case .anotherMac, .parked, .fork, .moving, .missing: nil
        }
    }

    public var line: String {
        let name = name
        let other = macName ?? mac ?? "another Mac"
        let checkpoint = sequence.map { ", checkpoint \($0)" } ?? ""
        let placed =
            switch place {
            case .thisMac: "\(name): on this Mac\(checkpoint), in \(store)."
            case .anotherMac: "\(name): on \(other)\(checkpoint), in \(store)."
            case .parked: "\(name): parked\(checkpoint), in \(store)."
            case .fork: "\(name): a fork here, as \(other) took the machine\(checkpoint), in \(store)."
            case .moving: "\(name): moving here\(checkpoint), from \(store)."
            case .enabling: "\(name): its first checkpoint to \(store) hasn't ended."
            case .missing: "\(name): no pointer in \(store)."
            }
        let ahead = prefetched.map {
            " \(ByteCountFormatter.string(fromByteCount: Int64(clamping: $0), countStyle: .binary)) prefetched."
        }
        return placed + (ahead ?? "")
    }
}
