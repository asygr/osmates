import Foundation

// Why a Windows machine's apps do not show alone (ADR-0249).
public enum SeamlessRefusal: Codable, Hashable, Sendable, Worded {
    case noAgent
    case notSignedIn
    // In points.
    case screenTooSmall(width: Int, height: Int)
    case noDisplayYet(machine: String)
    case desktopKept(String)

    public func description(in words: Wording) -> String {
        switch self {
        case .noAgent: words("The guest's agent does not answer, which lists the windows of its apps.")
        case .notSignedIn: words("Nobody is signed in to Windows.")
        case .screenTooSmall(let width, let height):
            words(
                "The screen's visible area is \(String(width)) by \(String(height)) points, under 1,024 by 720.")
        case .noDisplayYet(let machine): words("\(machine) shows no display yet.")
        case .desktopKept(let machine): words("\(machine) kept its desktop in its window.")
        }
    }
}
