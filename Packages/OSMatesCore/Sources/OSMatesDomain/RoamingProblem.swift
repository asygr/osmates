import Foundation

// What stops roaming, as `ServiceError.roaming` carries it (ADR-0260 point 26): the store, the machine's Mac, then this
// Mac's place among the store's Macs and the keys they share. Each names the store as this Mac knows it.
public enum RoamingProblem: Error, Codable, Hashable, Sendable, CustomStringConvertible {
    case unknownStore(String)
    // The write probe's step that showed it.
    case storeLacksConditionalWrites(store: String, reason: String)
    case storeIsPublic(store: String)
    // `status` is the store's answer, nil for an endpoint or a bucket this Mac won't use; `code` is the provider's
    // error code, empty when it gave none, and `reason` its message. A refused read names its object's `key`, which the
    // person deletes at the provider (ADR-0260 point 26). `detail` is what the client found wrong with an answer.
    case storeRefused(
        store: String, status: Int?, code: String, reason: String, key: String? = nil, detail: String? = nil)
    // A failed connection, or a 429 or 5xx at the last attempt: a write may or may not have landed.
    case storeUnavailable(store: String, reason: String, detail: String? = nil)
    // An object the store should hold is missing or isn't what OSMates wrote.
    case storeDamaged(store: String, reason: String, detail: String? = nil)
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

    public var description: String {
        explanation.description
    }

    // A 400 or a 501, as a store that doesn't take a conditional header answers one (ADR-0260 point 4).
    public var isConditionRefused: Bool {
        guard case .storeRefused(_, let status?, _, _, _, _) = self else { return false }
        return status == 400 || status == 501
    }

    // An object's key, a provider's code and why a signature failed stay out of the words, in the detail that the log
    // and the trail keep.
    public var explanation: Explanation {
        switch self {
        case .unknownStore(let name):
            Explanation(
                problem: "This Mac has no store named \(host: name).", suggestion: "Add the store first.",
                actions: [.roamingSettings(store: nil)], kind: .wrongInput)
        case .storeLacksConditionalWrites(let store, let reason):
            Explanation(
                problem: "\(host: store) doesn't check the conditions of its writes.",
                suggestion: "Use a provider that documents conditional writes: two Macs could otherwise run one "
                    + "machine at once.",
                kind: .wrongInput, detail: reason)
        case .storeIsPublic(let store):
            Explanation(
                problem: "\(host: store) lets anyone read its objects, without a signature.",
                suggestion: "Make the bucket private, then test the store again.", kind: .wrongInput)
        case .storeRefused(let store, let status, "RequestTimeTooSkewed", _, _, let detail):
            Explanation(
                problem: "\(host: store) refused the request: this Mac's clock is off.",
                suggestion: "Set the date and time automatically in System Settings, then try again.",
                actions: [.openDateAndTime], kind: .wrongInput,
                detail: Self.answer(status, "RequestTimeTooSkewed", detail))
        case .storeRefused(let store, let status?, let code, let reason, let key?, let detail):
            Explanation(
                problem: "\(host: store) refused this Mac's read of \(host: key)"
                    + (reason.isEmpty ? "." : ": \(guest: reason.clause)."),
                suggestion: "Check the store's access key. If its other requests work, someone with the store's "
                    + "credential may have written the object so that only they can read it: delete it at the "
                    + "provider.",
                kind: .failed, detail: Self.answer(status, code, detail))
        case .storeRefused(let store, let status?, let code, let reason, nil, let detail):
            Explanation(
                problem: "\(host: store) refused the request" + (reason.isEmpty ? "." : ": \(guest: reason.clause)."),
                suggestion: "Check the store's endpoint, region, bucket and access key.", kind: .failed,
                detail: Self.answer(status, code, detail))
        case .storeRefused(let store, nil, _, let reason, _, let detail):
            Explanation(
                problem: "\(host: store) can't be used: \(host: reason.clause).", kind: .wrongInput, detail: detail)
        case .storeUnavailable(let store, let reason, let detail):
            Explanation(
                problem: "\(host: store) can't be reached: \(host: reason.clause).",
                suggestion: "Check the Mac's connection, then try again.", kind: .temporary, detail: detail)
        case .storeDamaged(let store, let reason, let detail):
            Explanation(
                problem: "\(host: store) is damaged: \(host: reason.clause).",
                suggestion: "Someone with the store's credential may have deleted or changed its objects.",
                kind: .failed, detail: detail)
        case .onAnotherMac(let store, let machine, let mac, let name, let since, _):
            Explanation(
                problem: "\(host: machine) is on \(host: name ?? mac) since \(host: since.formatted(.iso8601)), as "
                    + "\(host: store) says.",
                suggestion: "Park it on that Mac, or force its move here: what that Mac did since its last checkpoint "
                    + "is then lost to this copy.",
                actions: [.moveHere(machine: machine, force: true)], kind: .wrongInput)
        case .movedAway(let store, let machine, let to):
            Explanation(
                problem: to.map {
                    "A forced move through \(host: store) took \(host: machine) to \(host: $0), so this copy no longer "
                        + "starts as it."
                } ?? "A forced move through \(host: store) took \(host: machine) from this Mac, so this copy no longer "
                    + "starts as it.",
                suggestion: "Delete this copy, clone it into a machine of its own, or force the machine's move back "
                    + "here.",
                actions: [.delete(name: machine), .moveHere(machine: machine, force: true)], kind: .wrongInput)
        case .parked(let machine):
            Explanation(
                problem: "\(host: machine) is parked on this Mac: its disks wait here for its next move.",
                suggestion: "Move the machine here first.", actions: [.moveHere(machine: machine, force: false)],
                kind: .wrongInput)
        case .pointerLost(let store, let machine, let mac?, let sequence):
            Explanation(
                problem: "\(host: store) holds no pointer for \(host: machine), and \(host: mac) took checkpoint "
                    + "\(sequence) of it after this Mac's newest.",
                suggestion: "Enable roaming for it again on that Mac, which has the machine, then move it here if you "
                    + "want it on this Mac. Or delete this copy, or clone it into a machine of its own to keep it.",
                actions: [.delete(name: machine)], kind: .wrongInput)
        case .pointerLost(let store, let machine, nil, let sequence):
            Explanation(
                problem: "\(host: store) holds no pointer for \(host: machine), and the Mac that took checkpoint "
                    + "\(sequence) of it after this Mac's newest is no longer in the store.",
                suggestion: "Delete this copy, or clone it into a machine of its own to keep it.",
                actions: [.delete(name: machine)], kind: .wrongInput)
        case .enableStopped(let store, let machine):
            Explanation(
                problem: "\(host: machine)'s first checkpoint to \(host: store) hasn't ended, and it doesn't start "
                    + "until it does.",
                suggestion: "Enable roaming for it again, which sends what is left, or disable it.",
                actions: [.roam(machine: machine, store: store)], kind: .wrongInput)
        case .pointerGone(let store, let machine):
            Explanation(
                problem: "\(host: machine)'s pointer is gone from \(host: store).",
                suggestion: "Someone with the store's credential may have deleted it. Enable roaming for the machine "
                    + "again, which makes the pointer again.",
                actions: [.roam(machine: machine, store: store)], kind: .failed)
        case .writeUnresolved(let store, let machine):
            Explanation(
                problem: "A write of \(host: machine)'s pointer to \(host: store) has no answer yet.",
                suggestion: "Check the Mac's connection, then try again: OSMates sends it again first.",
                kind: .temporary)
        case .rollbackRefused(let store, let machine, let held, let found):
            Explanation(
                problem: "\(host: store) holds checkpoint \(found) of \(host: machine), older than checkpoint \(held) "
                    + "this Mac saw: someone with the store's credential put back an older pointer.",
                suggestion: "The machine's Mac writes its own pointer again at its next start or checkpoint.",
                actions: [.roamingSettings(store: store)], kind: .failed)
        case .manifestTooNew(let store, let machine, let oldestReader):
            Explanation(
                problem:
                    "\(host: machine)'s checkpoint in \(host: store) needs OSMates \(host: oldestReader) or later.",
                suggestion: "Update OSMates on this Mac, then try again.", actions: [.checkForUpdates], kind: .failed)
        case .deviceNotApproved(let store):
            Explanation(
                problem: "This Mac isn't one of \(host: store)'s Macs yet.",
                suggestion: "Approve it on a Mac of the store, or join with the store's recovery key.",
                actions: [.roamingSettings(store: store)], kind: .wrongInput)
        case .rosterRollback(let store, let held):
            Explanation(
                problem:
                    "\(host: store) holds no roster as new as roster \(held), which this Mac verified: someone with the "
                    + "store's credential deleted rosters.",
                suggestion: "A change of the store's Macs on this Mac puts back the rosters it keeps.", kind: .failed)
        case .rosterMissing(let store, let number):
            Explanation(
                problem:
                    "Roster \(number) of \(host: store) is missing, and a later one is there: someone with the store's "
                    + "credential deleted it.",
                suggestion: "A change of the store's Macs on a Mac that holds it puts it back.", kind: .failed)
        case .rosterUnverified(let store, let number, let reason):
            Explanation(
                problem: "Roster \(number) of \(host: store) doesn't verify. Only someone with the store's credential "
                    + "could have put it there.",
                suggestion: "A change of the store's Macs on one of its Macs takes its place.", kind: .failed,
                detail: reason)
        case .rosterReplaced(let store, let number):
            Explanation(
                problem: "Roster \(number) of \(host: store) isn't the one this Mac verified. Someone with the store's "
                    + "credential deleted it, and a Mac of the store or its recovery key signed another in its place.",
                suggestion:
                    "Compare the store's Macs on each of them and remove any you don't know, then join the store again "
                    + "on this Mac with its recovery key.", kind: .failed)
        case .rosterReadmits(let store, let number):
            Explanation(
                problem: "The newest roster of \(host: store), in place of the ones this Mac verified from \(number) "
                    + "on, names a Mac that this Mac removed, or one that Mac let in.",
                suggestion: "On a Mac of the store, remove those Macs, then join the store again on this Mac with its "
                    + "recovery key.", kind: .failed)
        case .rosterTooNew(let store, let number):
            Explanation(
                problem: "Roster \(number) of \(host: store) is in a format a newer OSMates writes.",
                suggestion: "Update OSMates on this Mac, then try again.", actions: [.checkForUpdates], kind: .failed)
        case .keyProtectorTooNew(let store, let machine):
            Explanation(
                problem: "\(host: machine)'s key in \(host: store) is in a format a newer OSMates writes.",
                suggestion: "Update OSMates on this Mac, then try again.", actions: [.checkForUpdates], kind: .failed)
        case .objectUnverified(let store, let key, let reason) where RoamingObjectKey.pointerOwner(key) != nil:
            Explanation(
                problem: "The pointer in \(host: store) that says which Mac has the machine doesn't verify.",
                suggestion: "Someone with the store's credential may have changed it. Enable roaming for the machine "
                    + "again on the Mac that has it. If no Mac does, force its move here.",
                kind: .failed, detail: "\(key): \(reason)")
        case .objectUnverified(let store, let key, let reason):
            Explanation(
                problem: "In \(host: store), \(host: RoamingObjectKey.words(key)) doesn't verify.",
                suggestion: "Only a Mac of the store or its recovery key signs what it keeps there, so someone with "
                    + "the store's credential may have put it there.",
                kind: .failed, detail: "\(key): \(reason)")
        case .notARecipient(let store, let key):
            Explanation(
                problem: "In \(host: store), \(host: RoamingObjectKey.words(key)) isn't sealed to this Mac.",
                suggestion: "A Mac of the store seals it again to every Mac once it opens it.", kind: .failed,
                detail: key)
        case .recoveryKeyInvalid(let store):
            Explanation(
                problem: "That recovery key isn't the one \(host: store)'s newest roster names.",
                suggestion: "Check the key you typed, or ask a Mac of the store to approve this one.",
                kind: .wrongInput)
        }
    }

    // The store's status and code, and what the client found wrong with its answer.
    private static func answer(_ status: Int?, _ code: String, _ detail: String?) -> String {
        ([status.map { "HTTP \($0)" }, code, detail].compactMap { $0 }.filter { !$0.isEmpty }).joined(separator: ", ")
    }
}
