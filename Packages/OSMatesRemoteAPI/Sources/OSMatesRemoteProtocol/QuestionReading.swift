import OSMatesRemoteAPI

extension Components.Schemas.Question {
    // Members that came after version 1.0 and widen an Allow, and that this version's screens show. A version that adds
    // one to a screen adds it here.
    static let shownCriticalMembers: Set<String> = []

    // False for a question of a later Mac that this app can't show in full. Then: the Mac's words, Don't Allow, and
    // "Answer on your Mac".
    public var canBeAllowedHere: Bool {
        kind.known != nil && Set(critical ?? []).isSubset(of: Self.shownCriticalMembers)
    }

    // Whether a person may give this answer at all. Don't Allow is always one.
    public func offers(_ decision: Components.Schemas.GivenDecision) -> Bool {
        guard decision.isAllowed else { return true }
        let given = Set(decision.scopes ?? [])
        if let access = useMachine ?? createMachines {
            guard !given.isEmpty, given.isSubset(of: Set((access.needed + access.offered).map(\.scope))) else {
                return false
            }
        } else {
            guard given.isEmpty else { return false }
        }
        let offered = (durations ?? []).map(\.duration)
        // One copy of a file is offered beside the durations.
        guard let duration = decision.duration else { return offered.isEmpty || kind.known == .copyFile }
        return offered.contains(duration)
    }
}

extension Components.Schemas.GivenDecision {
    // The order of scopes, and a list that is empty or missing, say nothing.
    public func means(_ other: Components.Schemas.Decision) -> Bool {
        isAllowed == other.isAllowed && Set(scopes ?? []) == Set(other.scopes ?? []) && duration == other.duration
    }
}
