import Foundation

// `/v1/events`, client to host: an answer, recorded on the host by the device (ADR-0151 point 7).
public enum DeviceEventRequest: Codable, Hashable, Sendable {
    case answer(ApprovalID, ApprovalAnswer)
    // Sign In a macOS or Windows machine from the password the host keeps, typed by osmatesd (ADR-0034, ADR-0174).
    case signIn(machine: String, assumingLocked: Bool)
    // Take Control, Resume Agent or End Agent Session, as the machine's window does them (ADR-0085, ADR-0174).
    case control(machine: String, change: PersonControl)
    // What Undo Agent Session returns to, then the revert to that snapshot alone (ADR-0079).
    case sessionUndo(machine: String)
    case undoAgentSession(machine: String, expecting: UUID)
    case power(machine: String, action: RemoteMachinePower)

    public var isWithinBounds: Bool {
        switch self {
        case .signIn(let machine, _), .control(let machine, _), .sessionUndo(let machine),
            .undoAgentSession(let machine, _), .power(let machine, _):
            (1...RemoteMachine.maximumReference).contains(machine.utf8.count)
        case .answer(_, .deny): true
        case .answer(_, .allow(_, let scopes, let folder, _)):
            scopes.count <= AgentScope.allCases.count && (folder?.utf8.count ?? 0) <= 4096
        }
    }
}
