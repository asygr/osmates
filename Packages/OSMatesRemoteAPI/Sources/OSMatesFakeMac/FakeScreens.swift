import Foundation
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OSMatesScreenViewer
import OSMatesScreenWire
import Synchronization

// The tickets for screens, and the views that are open.
public final class FakeScreens: Sendable {
    private struct Ticket {
        var machine: Components.Schemas.Machine
        var caller: String?
        var end: Date
    }

    private struct State {
        var tickets: [String: Ticket] = [:]
        var open: [(machineID: String, screen: FakeScreen)] = []
        var ticketCount = 0
    }

    private static let lifetime: TimeInterval = 30

    private let looks: [String: ScreenLook]
    private let now: @Sendable () -> Date
    private let state = Mutex(State())

    init(looks: [String: ScreenLook], now: @escaping @Sendable () -> Date) {
        self.looks = looks
        self.now = now
    }

    func ticket(for machine: Components.Schemas.Machine) -> Components.Schemas.SocketTicket {
        let end = now() + Self.lifetime
        let id = state.withLock { state in
            state.ticketCount += 1
            let id = "screen\(state.ticketCount)"
            state.tickets[id] = Ticket(machine: machine, caller: Caller.current?.id, end: end)
            return id
        }
        return .init(path: "/v1/sockets/\(id)", _protocol: ScreenWire.subprotocol, expiresAt: end)
    }

    // What the upgrade at a ticket's path leads to. Nil for a ticket that was used, is over or is somebody else's.
    public func open(_ path: String, by caller: String?) -> FakeScreen? {
        let ticket = state.withLock { $0.tickets.removeValue(forKey: String(path.split(separator: "/").last ?? "")) }
        guard let ticket, ticket.caller == caller, ticket.end > now() else { return nil }
        let machine = ticket.machine
        let screen = FakeScreen(
            displays: machine.displays.map {
                ScreenDisplay(
                    id: UInt8(clamping: $0.id), isPrimary: $0.isPrimary, width: UInt16(clamping: $0.width),
                    height: UInt16(clamping: $0.height))
            },
            takesInput: Self.takesInput(machine), look: looks[machine.summary.id])
        state.withLock { state in
            state.open.removeAll { $0.screen.isClosed }
            state.open.append((machine.summary.id, screen))
        }
        return screen
    }

    // The newest view of a machine.
    public func screen(of machineID: String) -> FakeScreen? {
        state.withLock { $0.open.last { $0.machineID == machineID && !$0.screen.isClosed }?.screen }
    }

    func follow(_ machine: Components.Schemas.Machine) {
        let screens = state.withLock { state in
            state.open.filter { $0.machineID == machine.summary.id }.map(\.screen)
        }
        for screen in screens {
            if Self.isOn(machine) {
                screen.set(takesInput: Self.takesInput(machine))
            } else {
                screen.end(.machineStopped)
            }
        }
    }

    static func isOn(_ machine: Components.Schemas.Machine) -> Bool { machine.summary.state.known == .running }

    private static func takesInput(_ machine: Components.Schemas.Machine) -> Bool {
        isOn(machine) && machine.summary.agent?.isPaused != false
    }
}

extension FakeAPI {
    public func openView(_ input: Operations.OpenView.Input) async throws -> Operations.OpenView.Output {
        let machine = try machine(input.path.machineId)
        guard FakeScreens.isOn(machine) else {
            throw ProblemError(409, .machineNotRunning, "“\(machine.summary.name)” isn’t running.")
        }
        return .created(.init(body: .json(screens.ticket(for: machine))))
    }

    public func takeControl(_ input: Operations.TakeControl.Input) async throws -> Operations.TakeControl.Output {
        .ok(.init(body: .json(try pauseAgent(of: input.path.machineId, true))))
    }

    public func returnControl(_ input: Operations.ReturnControl.Input) async throws -> Operations.ReturnControl.Output {
        .ok(.init(body: .json(try pauseAgent(of: input.path.machineId, false))))
    }

    private func pauseAgent(of machineID: String, _ isPaused: Bool) throws -> Components.Schemas.AgentHold {
        guard var agent = try machine(machineID).summary.agent else {
            throw ProblemError(409, .noAgent, "No agent uses this machine.")
        }
        agent.isPaused = isPaused
        change(machineID) { [agent] in $0.summary.agent = agent }
        return agent
    }
}
