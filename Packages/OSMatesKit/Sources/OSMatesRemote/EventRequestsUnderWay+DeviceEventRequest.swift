import OSMatesDomain

extension EventRequestsUnderWay.Work {
    init?(_ request: DeviceEventRequest) {
        switch request {
        case .signIn(let machine, _): self = .signIn(machine)
        case .control(let machine, let change): self = .control(machine, change)
        case .sessionUndo(let machine): self = .sessionUndo(machine)
        case .undoAgentSession(let machine, let snapshot): self = .undo(machine, snapshot)
        case .power(let machine, let action): self = .power(machine, action)
        case .answer: return nil
        }
    }
}
