import Foundation

// The machines that a person settles before the store leaves this Mac, or this Mac the store.
public struct RoamingMachinesFirst: Codable, Hashable, Sendable {
    public enum Change: String, Codable, Hashable, Sendable {
        case removeStore
        case removeThisMac
    }

    public var change: Change
    public var here: [String]
    public var enabling: [String]
    public var arriving: [String]

    public init(change: Change, here: [String] = [], enabling: [String] = [], arriving: [String] = []) {
        self.change = change
        self.here = here
        self.enabling = enabling
        self.arriving = arriving
    }

    public var isEmpty: Bool { here.isEmpty && enabling.isEmpty && arriving.isEmpty }

    func description(store: String, in words: Wording) -> String {
        var sentences: [String] = []
        if !here.isEmpty {
            let names = words.list(here)
            sentences.append(
                change == .removeStore
                    ? words("Park or disable \(names) before removing \(store) from this Mac.")
                    : words("Park \(names) before removing this Mac from \(store)."))
        }
        if !enabling.isEmpty {
            let names = words.list(enabling)
            sentences.append(
                change == .removeStore
                    ? words("Disable \(names) before removing \(store) from this Mac.")
                    : words("Disable \(names) before removing this Mac from \(store)."))
        }
        if !arriving.isEmpty {
            let names = words.list(arriving)
            sentences.append(
                change == .removeStore
                    ? words(
                        """
                        Move \(names) here again or delete the copy here before removing \(store) from this Mac.
                        """)
                    : words("Move \(names) here again and park it before removing this Mac from \(store)."))
        }
        return sentences.joined(separator: " ")
    }
}

// What stops roaming, as `ServiceError.roaming` carries it (ADR-0260 point 26): the store, the machine's Mac, then this
// Mac's place among the store's Macs and the keys they share. Each names the store as this Mac knows it.
public enum RoamingProblem: Error, Codable, Hashable, Sendable, Worded {
    case unknownStore(String)
    // The write probe's step that showed it.
    case storeLacksConditionalWrites(store: String, reason: String)
    case storeIsPublic(store: String)
    // `status` is the store's answer, nil for an endpoint or a bucket this Mac won't use; `code` is the provider's
    // error code, empty when it gave none, and `reason` its message. A refused read names its object's `key`, which the
    // person deletes at the provider (ADR-0260 point 26). `detail` is what the client found wrong with an answer.
    case storeRefused(
        store: String, status: Int?, code: String, reason: RoamingStoreReason, key: String? = nil, detail: String? = nil
    )
    // A failed connection, or a 429 or 5xx at the last attempt: a write may or may not have landed.
    case storeUnavailable(store: String, reason: RoamingStoreReason, detail: String? = nil)
    // An object the store should hold is missing or isn't what OSMates wrote.
    case storeDamaged(store: String, reason: RoamingStoreReason, detail: String? = nil)
    // Another Mac has the machine: `mac` is its device ID and `name` its name where this Mac opens the roster's names.
    // A forced move names that Mac and `sequence` back, so that it replaces only the pointer the person was shown.
    case onAnotherMac(store: String, machine: String, mac: String, name: String?, since: Date, sequence: UInt64)
    // A forced move took the machine to another Mac, named by its name or device ID: this copy no longer starts as it.
    case movedAway(store: String, machine: String, to: String?)
    // Another Mac of the store has the machine, or none does and it waits in the store: this bundle is its seed.
    case parked(machine: String)
    // The store holds no pointer for the machine, and `mac`, by its name or device ID, signed checkpoint `sequence`
    // above this Mac's newest: the machine went on there. Nil when a roster removed that Mac since.
    case pointerLost(store: String, machine: String, mac: String?, sequence: UInt64)
    // A `roam enable` here that hasn't ended: the machine doesn't start until it does, or its roaming ends.
    case enableStopped(store: String, machine: String)
    // The store holds no pointer for a machine whose disks are this Mac's, and no other Mac took it since: `roam
    // enable` makes the pointer again.
    case pointerGone(store: String, machine: String)
    // A write of the machine's pointer has no answer yet; the next request that reaches the store sends it again.
    case writeUnresolved(store: String, machine: String)
    // The store holds an older pointer or manifest than this Mac kept, at `found`.
    case rollbackRefused(store: String, machine: String, held: UInt64, found: UInt64)
    // A newer OSMates made the checkpoint.
    case manifestTooNew(store: String, machine: String, oldestReader: String)
    case deviceNotApproved(store: String)
    // The store holds no roster as new as the one this Mac verified.
    case rosterRollback(store: String, held: UInt64)
    // A roster after this Mac's newest is missing, and a later one is there.
    case rosterMissing(store: String, number: UInt64)
    case rosterUnverified(store: String, number: UInt64, reason: String)
    // A roster at a number this Mac verified, with other bytes, that the roster before it signs.
    case rosterReplaced(store: String, number: UInt64)
    // The newest roster of the rosters in place of this Mac's from `number` on names a Mac that this Mac's own
    // removed there, or one that Mac let in.
    case rosterReadmits(store: String, number: UInt64)
    // A roster in a format a newer build writes, which this one leaves in place.
    case rosterTooNew(store: String, number: UInt64)
    case objectUnverified(store: String, key: String, reason: String)
    // A key protector in a format a newer build writes, which this one leaves in place.
    case keyProtectorTooNew(store: String, machine: String)
    case notARecipient(store: String, key: String)
    // The recovery key typed is not the one the store's newest roster names.
    case recoveryKeyInvalid(store: String)
    // What a person asked for that the store's or the machine's state refuses.
    case storeNameInvalid
    case storeNameTaken(String)
    case noStore
    case noStoreNamed(count: Int)
    case systemDoesNotRoam
    case kindDoesNotRoam(machine: String)
    case roamsAlready(machine: String, store: String)
    case notRoaming(machine: String)
    case notInAnyStore(machine: String)
    case shutDownToPark(machine: String)
    case shutDownToMoveHere(machine: String)
    case tpmNotSealed(machine: String)
    case machinesFirst(store: String, RoamingMachinesFirst)
    case notAMac(store: String, device: String)
    case joinRequestGone(store: String, device: String)
    case fingerprintDiffers(device: String, fingerprint: String)
    case ownRecoveryKey
    case recoveryKeyChanged(store: String, roster: UInt64, shown: UInt64)

    public func description(in words: Wording) -> String {
        explanation(in: words).description
    }

    // A 400 or a 501, as a store that doesn't take a conditional header answers one (ADR-0260 point 4).
    public var isConditionRefused: Bool {
        guard case .storeRefused(_, let status?, _, _, _, _) = self else { return false }
        return status == 400 || status == 501
    }

    // An object's key, a provider's code and why a signature failed stay out of the words, in the detail that the log
    // and the trail keep.
    public var explanation: Explanation { explanation(in: .english) }

    public func explanation(in words: Wording) -> Explanation {
        switch self {
        case .unknownStore(let name):
            words.explanation(
                problem: "This Mac has no store named \(name).", suggestion: "Add the store first.",
                actions: [.roamingSettings(store: nil)], kind: .wrongInput)
        case .storeLacksConditionalWrites(let store, let reason):
            words.explanation(
                problem: "\(store) doesn't check the conditions of its writes.",
                suggestion: """
                    Use a provider that documents conditional writes: two Macs could otherwise run one machine at \
                    once.
                    """,
                kind: .wrongInput, detail: reason)
        case .storeIsPublic(let store):
            words.explanation(
                problem: "\(store) lets anyone read its objects, without a signature.",
                suggestion: "Make the bucket private, then test the store again.", kind: .wrongInput)
        case .storeRefused(let store, let status, "RequestTimeTooSkewed", _, _, let detail):
            words.explanation(
                problem: "\(store) refused the request: this Mac's clock is off.",
                suggestion: "Set the date and time automatically in System Settings, then try again.",
                actions: [.openDateAndTime], kind: .wrongInput,
                detail: Self.answer(status, "RequestTimeTooSkewed", detail))
        case .storeRefused(let store, let status?, let code, let reason, let key?, let detail):
            words.explanation(
                problem: reason.isEmpty
                    ? "\(store) refused this Mac's read of \(key)."
                    : "\(store) refused this Mac's read of \(key): \(words.guest(reason.description(in: words).clause)).",
                suggestion: """
                    Check the store's access key. If its other requests work, someone with the store's credential \
                    may have written the object so that only they can read it: delete it at the provider.
                    """,
                kind: .failed, detail: Self.answer(status, code, detail))
        case .storeRefused(let store, let status?, let code, let reason, nil, let detail):
            words.explanation(
                problem: reason.isEmpty
                    ? "\(store) refused the request."
                    : "\(store) refused the request: \(words.guest(reason.description(in: words).clause)).",
                suggestion: "Check the store's endpoint, region, bucket and access key.", kind: .failed,
                detail: Self.answer(status, code, detail))
        case .storeRefused(let store, nil, _, let reason, _, let detail):
            words.explanation(
                problem: "\(store) can't be used: \(reason.description(in: words).clause).", kind: .wrongInput,
                detail: detail)
        case .storeUnavailable(let store, let reason, let detail):
            words.explanation(
                problem: "\(store) can't be reached: \(reason.description(in: words).clause).",
                suggestion: "Check the Mac's connection, then try again.", kind: .temporary, detail: detail)
        case .storeDamaged(let store, let reason, let detail):
            words.explanation(
                problem: "\(store) is damaged: \(reason.description(in: words).clause).",
                suggestion: "Someone with the store's credential may have deleted or changed its objects.",
                kind: .failed, detail: detail)
        case .onAnotherMac(let store, let machine, let mac, let name, let since, _):
            words.explanation(
                problem: "\(machine) is on \(name ?? mac) since \(words.moment(since)), as \(store) says.",
                suggestion: """
                    Park it on that Mac, or force its move here: what that Mac did since its last checkpoint is \
                    then lost to this copy.
                    """,
                actions: [.moveHere(machine: machine, force: true)], kind: .wrongInput)
        case .movedAway(let store, let machine, let to):
            words.explanation(
                problem: to.map {
                    """
                    A forced move through \(store) took \(machine) to \($0), so this copy no longer starts as it.
                    """
                } ?? """
                    A forced move through \(store) took \(machine) from this Mac, so this copy no longer starts as \
                    it.
                    """,
                suggestion: """
                    Delete this copy, clone it into a machine of its own, or force the machine's move back here.
                    """,
                actions: [.delete(name: machine), .moveHere(machine: machine, force: true)], kind: .wrongInput)
        case .parked(let machine):
            words.explanation(
                problem: "\(machine) is parked on this Mac: its disks wait here for its next move.",
                suggestion: "Move the machine here first.", actions: [.moveHere(machine: machine, force: false)],
                kind: .wrongInput)
        case .pointerLost(let store, let machine, let mac?, let sequence):
            words.explanation(
                problem: """
                    \(store) holds no pointer for \(machine), and \(mac) took checkpoint \(sequence) of it after \
                    this Mac's newest.
                    """,
                suggestion: """
                    Enable roaming for it again on that Mac, which has the machine, then move it here if you want \
                    it on this Mac. Or delete this copy, or clone it into a machine of its own to keep it.
                    """,
                actions: [.delete(name: machine)], kind: .wrongInput)
        case .pointerLost(let store, let machine, nil, let sequence):
            words.explanation(
                problem: """
                    \(store) holds no pointer for \(machine), and the Mac that took checkpoint \(sequence) of it \
                    after this Mac's newest is no longer in the store.
                    """,
                suggestion: "Delete this copy, or clone it into a machine of its own to keep it.",
                actions: [.delete(name: machine)], kind: .wrongInput)
        case .enableStopped(let store, let machine):
            words.explanation(
                problem: "\(machine)'s first checkpoint to \(store) hasn't ended, and it doesn't start until it does.",
                suggestion: "Enable roaming for it again, which sends what is left, or disable it.",
                actions: [.roam(machine: machine, store: store)], kind: .wrongInput)
        case .pointerGone(let store, let machine):
            words.explanation(
                problem: "\(machine)'s pointer is gone from \(store).",
                suggestion: """
                    Someone with the store's credential may have deleted it. Enable roaming for the machine again, \
                    which makes the pointer again.
                    """,
                actions: [.roam(machine: machine, store: store)], kind: .failed)
        case .writeUnresolved(let store, let machine):
            words.explanation(
                problem: "A write of \(machine)'s pointer to \(store) has no answer yet.",
                suggestion: "Check the Mac's connection, then try again: OSMates sends it again first.",
                kind: .temporary)
        case .rollbackRefused(let store, let machine, let held, let found):
            words.explanation(
                problem: """
                    \(store) holds checkpoint \(found) of \(machine), older than checkpoint \(held) this Mac saw: \
                    someone with the store's credential put back an older pointer.
                    """,
                suggestion: "The machine's Mac writes its own pointer again at its next start or checkpoint.",
                actions: [.roamingSettings(store: store)], kind: .failed)
        case .manifestTooNew(let store, let machine, let oldestReader):
            words.explanation(
                problem:
                    "\(machine)'s checkpoint in \(store) needs OSMates \(oldestReader) or later.",
                suggestion: "Update OSMates on this Mac, then try again.", actions: [.checkForUpdates], kind: .failed)
        case .deviceNotApproved(let store):
            words.explanation(
                problem: "This Mac isn't one of \(store)'s Macs yet.",
                suggestion: "Approve it on a Mac of the store, or join with the store's recovery key.",
                actions: [.roamingSettings(store: store)], kind: .wrongInput)
        case .rosterRollback(let store, let held):
            words.explanation(
                problem:
                    """
                    \(store) holds no roster as new as roster \(held), which this Mac verified: someone with \
                    the store's credential deleted rosters.
                    """,
                suggestion: "A change of the store's Macs on this Mac puts back the rosters it keeps.", kind: .failed)
        case .rosterMissing(let store, let number):
            words.explanation(
                problem:
                    """
                    Roster \(number) of \(store) is missing, and a later one is there: someone with the store's \
                    credential deleted it.
                    """,
                suggestion: "A change of the store's Macs on a Mac that holds it puts it back.", kind: .failed)
        case .rosterUnverified(let store, let number, let reason):
            words.explanation(
                problem: """
                    Roster \(number) of \(store) doesn't verify. Only someone with the store's credential could \
                    have put it there.
                    """,
                suggestion: "A change of the store's Macs on one of its Macs takes its place.", kind: .failed,
                detail: reason)
        case .rosterReplaced(let store, let number):
            words.explanation(
                problem: """
                    Roster \(number) of \(store) isn't the one this Mac verified. Someone with the store's \
                    credential deleted it, and a Mac of the store or its recovery key signed another in its place.
                    """,
                suggestion:
                    """
                    Compare the store's Macs on each of them and remove any you don't know, then join the store \
                    again on this Mac with its recovery key.
                    """, kind: .failed)
        case .rosterReadmits(let store, let number):
            words.explanation(
                problem: """
                    The newest roster of \(store), in place of the ones this Mac verified from \(number) on, names \
                    a Mac that this Mac removed, or one that Mac let in.
                    """,
                suggestion: """
                    On a Mac of the store, remove those Macs, then join the store again on this Mac with its \
                    recovery key.
                    """, kind: .failed)
        case .rosterTooNew(let store, let number):
            words.explanation(
                problem: "Roster \(number) of \(store) is in a format a newer OSMates writes.",
                suggestion: "Update OSMates on this Mac, then try again.", actions: [.checkForUpdates], kind: .failed)
        case .keyProtectorTooNew(let store, let machine):
            words.explanation(
                problem: "\(machine)'s key in \(store) is in a format a newer OSMates writes.",
                suggestion: "Update OSMates on this Mac, then try again.", actions: [.checkForUpdates], kind: .failed)
        case .objectUnverified(let store, let key, let reason) where RoamingObjectKey.pointerOwner(key) != nil:
            words.explanation(
                problem: "The pointer in \(store) that says which Mac has the machine doesn't verify.",
                suggestion: """
                    Someone with the store's credential may have changed it. Enable roaming for the machine again \
                    on the Mac that has it. If no Mac does, force its move here.
                    """,
                kind: .failed, detail: "\(key): \(reason)")
        case .objectUnverified(let store, let key, let reason):
            words.explanation(
                problem: "In \(store), \(RoamingObjectKey.words(key, in: words)) doesn't verify.",
                suggestion: """
                    Only a Mac of the store or its recovery key signs what it keeps there, so someone with the \
                    store's credential may have put it there.
                    """,
                kind: .failed, detail: "\(key): \(reason)")
        case .notARecipient(let store, let key):
            words.explanation(
                problem: "In \(store), \(RoamingObjectKey.words(key, in: words)) isn't sealed to this Mac.",
                suggestion: "A Mac of the store seals it again to every Mac once it opens it.", kind: .failed,
                detail: key)
        case .recoveryKeyInvalid(let store):
            words.explanation(
                problem: "That recovery key isn't the one \(store)'s newest roster names.",
                suggestion: "Check the key you typed, or ask a Mac of the store to approve this one.",
                kind: .wrongInput)
        case .storeNameInvalid, .storeNameTaken, .noStore, .noStoreNamed, .systemDoesNotRoam, .kindDoesNotRoam,
            .roamsAlready, .notRoaming, .notInAnyStore, .shutDownToPark, .shutDownToMoveHere, .tpmNotSealed,
            .machinesFirst, .notAMac, .joinRequestGone, .fingerprintDiffers, .ownRecoveryKey, .recoveryKeyChanged:
            Explanation(problem: refusal(in: words), kind: .wrongInput)
        }
    }

    private func refusal(in words: Wording) -> String {
        switch self {
        case .storeNameInvalid:
            words(
                """
                A store's name is 1 to \(RoamingStoreName.longest) letters, digits, -, _ and ., not starting with - \
                or .
                """)
        case .storeNameTaken(let name):
            words("This Mac has a store named \(name) already.")
        case .noStore:
            words("This Mac has no store.")
        case .noStoreNamed(let count):
            words("Name the store: this Mac has \(count).")
        case .systemDoesNotRoam:
            words("Only Windows and Linux machines move between Macs.")
        case .kindDoesNotRoam(let machine):
            words("\(machine) is a template or a throwaway machine, which don't roam.")
        case .roamsAlready(let machine, let store):
            words("\(machine) roams through \(store) already.")
        case .notRoaming(let machine):
            words("\(machine) doesn't roam.")
        case .notInAnyStore(let machine):
            words("No store of this Mac holds a machine named \(machine).")
        case .shutDownToPark(let machine):
            words("Shut down \(machine) before parking it.")
        case .shutDownToMoveHere(let machine):
            words("Shut down \(machine) before moving the machine here.")
        case .tpmNotSealed(let machine):
            words("\(machine)'s TPM state isn't sealed yet: start it and shut it down once, then try again.")
        case .machinesFirst(let store, let machines):
            machines.description(store: store, in: words)
        case .notAMac(let store, let device):
            words("\(device) is not one of \(store)'s Macs.")
        case .joinRequestGone(let store, let device):
            words("\(store) has no request to join from \(device).")
        case .fingerprintDiffers(let device, let fingerprint):
            words(
                """
                \(device)'s request doesn't show the fingerprint \(fingerprint): list the store's Macs again and \
                compare the fingerprint it shows now.
                """)
        case .ownRecoveryKey:
            words("This Mac has a recovery key of its own, which covers its machines that don't roam.")
        case .recoveryKeyChanged(let store, let roster, let shown):
            words("\(store)'s roster \(roster) names another recovery key than roster \(shown) did.")
        default:
            description(in: words)
        }
    }

    // The store's status and code, and what the client found wrong with its answer.
    private static func answer(_ status: Int?, _ code: String, _ detail: String?) -> String {
        ([status.map { "HTTP \($0)" }, code, detail].compactMap { $0 }.filter { !$0.isEmpty }).joined(separator: ", ")
    }
}
