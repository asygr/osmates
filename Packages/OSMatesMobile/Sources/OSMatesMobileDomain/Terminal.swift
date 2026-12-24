import Foundation

public struct TerminalSize: Hashable, Sendable {
    public var columns: Int
    public var rows: Int

    public init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
    }
}

// Why a shell is over.
public enum ShellEnd: Error, Hashable, Sendable {
    // Nil when it was ended without a status.
    case exited(Int?)
    case machineStopped
    case deviceRemoved
    // The connection broke, and what ran in the shell ended with it.
    case lost
}

// Why no shell opened over a connection that did.
public enum ShellFailure: Error, Hashable, Sendable {
    // Another SSH server than the one the Mac named.
    case otherHost
    // The machine doesn't take this device's key.
    case notAdmitted
    case keys(KeyFailure)
    case ended(ShellEnd)
    // The two sides didn't understand each other.
    case failed
}
