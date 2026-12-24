import Foundation
import OSMatesApplication
import OSMatesDomain

// What a machine's Overview and Info inspector show: its row, what osmatesd and the guest last said of it, its last
// screen and how ssh reaches it (ADR-0155).
public struct MachineOverviewFacts: Hashable, Sendable {
    public struct SSH: Hashable, Sendable {
        // The address ssh dials first, from the guest's and the Mac's networks; nil until the guest has one.
        public var address: IPv4Address?
        public var command: String
        public var hostName: String
        // The Include in ~/.ssh/config, which ssh by name and VS Code need (ADR-0056).
        public var byName: Bool
        public var hasVSCode: Bool
        // A terminal or VS Code is being opened for some machine.
        public var isOpening: Bool

        public init(
            address: IPv4Address? = nil, command: String, hostName: String, byName: Bool, hasVSCode: Bool = false,
            isOpening: Bool = false
        ) {
            self.address = address
            self.command = command
            self.hostName = hostName
            self.byName = byName
            self.hasVSCode = hasVSCode
            self.isOpening = isOpening
        }
    }

    public var entry: LibraryEntry
    // Nil until osmatesd answered for this machine.
    public var info: MachineInfo?
    // The last time the library asked, osmatesd did not answer: what shows may be out of date.
    public var infoIsStale: Bool
    public var thumbnail: MachineThumbnail?
    public var ssh: SSH
    public var discBlock: LibraryEntry.DiscBlock?
    public var actions: MachineActions
    // This Mac's names for Apple's layouts (ADR-0125).
    public var keyboardLayoutNames: [String: String]
    // A start the machine's TPM refused, newer than its failure, which the app keeps while the machine stays as the
    // start left it (ADR-0260 point 23).
    public var tpmRefusal: Explanation?

    public init(
        entry: LibraryEntry, info: MachineInfo? = nil, infoIsStale: Bool = false, thumbnail: MachineThumbnail? = nil,
        ssh: SSH, discBlock: LibraryEntry.DiscBlock? = nil, actions: MachineActions? = nil,
        keyboardLayoutNames: [String: String] = [:], tpmRefusal: Explanation? = nil
    ) {
        self.entry = entry
        self.info = info.flatMap { $0.status.id == entry.id ? $0 : nil }
        self.infoIsStale = infoIsStale
        self.thumbnail = thumbnail
        self.ssh = ssh
        self.discBlock = discBlock ?? entry.discBlock
        self.actions = actions ?? MachineActions(MachineCondition(entry, info: self.info))
        self.keyboardLayoutNames = keyboardLayoutNames
        self.tpmRefusal = tpmRefusal
    }

    // A throwaway clone the library still lists while it is shut down: osmatesd kept it, and says why (ADR-0082
    // point 11).
    public var keptReason: FailureReason? {
        guard entry.isTemporary, entry.condition.phase.isOff else { return nil }
        return entry.configuration?.workspace?.outstanding
    }

    // What osmatesd knows is wrong with a roaming machine, with its next step, which a roam job that runs may be
    // (ADR-0260 point 23).
    public var roamingProblem: Explanation? {
        entry.roam == nil ? entry.configuration?.roamingStatus?.problem : nil
    }

    // A machine whose first checkpoint stopped stops roaming from the Overview: Machine Settings doesn't open for it.
    public var stopsRoaming: Bool {
        guard entry.roam == nil, let status = entry.configuration?.roamingStatus else { return false }
        return RoamingPlace(status) == .enabling
    }

    // The library's own actions of a failure, as buttons beside it (ADR-0104).
    public var failure: Explanation? {
        guard var failure = tpmRefusal ?? entry.failure else { return nil }
        failure.actions = entry.libraryActions(of: failure)
        return failure
    }

    // osmatesd's words for a failed or suspended machine without an explanation, as for a worker that exited.
    public var failureDetail: FailureReason? {
        guard entry.failure == nil else { return nil }
        return switch entry.state {
        case .failed(let detail), .suspended(_, let detail): detail
        default: nil
        }
    }
}

extension LibraryModel {
    public func overviewFacts(of entry: LibraryEntry) -> MachineOverviewFacts {
        let info = selectedInfo.flatMap { $0.status.id == entry.id ? $0 : nil }
        return MachineOverviewFacts(
            entry: entry, info: info, infoIsStale: selection == entry.id && selectedInfoIsStale,
            thumbnail: thumbnails[entry.id],
            ssh: MachineOverviewFacts.SSH(
                address: sshAddress(of: entry), command: sshCommand(of: entry), hostName: sshHostName(of: entry),
                byName: isSSHConfigured, hasVSCode: hasVSCode, isOpening: pendingSSH != nil),
            discBlock: discBlock(of: entry), actions: actions(of: entry), keyboardLayoutNames: keyboardLayoutNames,
            tpmRefusal: tpmRefusals[entry.id]?.explanation)
    }
}
