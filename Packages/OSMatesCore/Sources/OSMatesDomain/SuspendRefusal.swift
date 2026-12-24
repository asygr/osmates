import Foundation

// Why a machine cannot suspend now, which a quit's question words for the person (ADR-0064, ADR-0091).
public enum SuspendRefusal: Codable, Hashable, Sendable, Worded {
    // A throwaway clone, an installation or a spec without a suspension place.
    case noPlace
    // The engine cannot save this machine's configuration, with its reason.
    case unsupported(FailureReason)
    case starting
    case notRunning
    // The host holds the guest; the person's own pause is no refusal.
    case held(PauseReason)
    case shuttingDown
    // Its saved memory would not load (ADR-0079 point 13).
    case memoryRefused(SavedMemoryRefusal)
    case saveFailed(FailureReason)

    public func description(in words: Wording) -> String {
        switch self {
        case .noPlace:
            words(
                """
                it has no place for its memory, as a temporary machine, an installation or a spec without one
                """)
        case .unsupported(let reason): words.reason(reason)
        case .starting: words("it is still starting")
        case .notRunning: words("it is not running")
        case .held(let reason): words("it is paused: \(reason.cause(in: words))")
        case .shuttingDown: words("it is shutting down")
        case .memoryRefused(let refusal): refusal.description(in: words)
        case .saveFailed(let reason): words("its save failed: \(words.reason(reason))")
        }
    }
}
