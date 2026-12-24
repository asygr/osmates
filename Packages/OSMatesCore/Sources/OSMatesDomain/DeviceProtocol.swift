import Foundation

// What the person's Macs say to each other over This Network's connections (ADR-0151).
public enum DeviceProtocol {
    // Two Macs on different versions refuse each other and say which to update.
    public static let version = 1
    public static let versionField = "OSMates-Device-Protocol"
    public static let textRecord = ["v": "1"]

    public enum Route: String, Codable, Hashable, Sendable, CaseIterable {
        case pair = "/v1/pair"
        case events = "/v1/events"
        case mcp = "/v1/mcp"
        // A machine's view, named by `machine` in the query; binary view messages after the host's opening (ADR-0174).
        case view = "/v1/view"
    }

    // A view's request target: its route and the machine, which the host reads from the query alone.
    public static func viewTarget(machine: String) -> String {
        var components = URLComponents()
        components.path = Route.view.rawValue
        components.queryItems = [URLQueryItem(name: "machine", value: machine)]
        return components.string ?? Route.view.rawValue
    }

    // The machine of a view's request target; nil for another target, none, or more than one.
    public static func viewMachine(of target: String) -> String? {
        guard let components = URLComponents(string: target), components.path == Route.view.rawValue,
            let items = components.queryItems, items.count == 1, items[0].name == "machine",
            let machine = items[0].value, (1...RemoteMachine.maximumReference).contains(machine.utf8.count)
        else { return nil }
        return machine
    }

    // An MCP line, as `osmates mcp` takes them on standard input; a screenshot's result is the largest.
    public static let maximumLine = 16 << 20
    // Any other frame: a pairing message, an event or an answer.
    public static let maximumFrame = 1 << 20
    // The machines and questions an event lists.
    public static let maximumMachines = 512
    public static let maximumQuestions = 64
}

extension RemoteDialRoute {
    public var route: DeviceProtocol.Route {
        switch self {
        case .pair: .pair
        case .events: .events
        case .mcp: .mcp
        case .view: .view
        // The remote API's paths are its document's, and osmates-remoted never dials them here.
        case .known: .events
        }
    }

    // What the dial asks for on its WebSocket's request line.
    public var target: String {
        if case .view(let machine) = self { DeviceProtocol.viewTarget(machine: machine) } else { route.rawValue }
    }
}
