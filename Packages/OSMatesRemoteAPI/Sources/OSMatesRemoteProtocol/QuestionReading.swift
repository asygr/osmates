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
        guard decision.isAllowed else { return decision.duration == nil }
        return decision.duration.map(durations.contains) == true
    }
}
