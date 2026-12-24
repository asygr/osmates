import OSMatesMobileDomain
import Observation

// The app's places: tabs in a compact width, rows of the sidebar in a regular one.
public enum AppTab: String, Hashable, CaseIterable, Sendable { case machines, questions, settings }

// Every page over a place's first one. SwiftUI traps when a column's path changes its type, so there is one type.
public enum Route: Hashable, Sendable {
    case mac(String)
    case question(QuestionReference)
    case notifications
    case screen(MachineReference)
    case about
    case licenses
    case license(String)
    case snapshots(MachineReference)
    case snapshot(MachineReference, id: String)
    case activity(MachineReference)
    case machineSettings(MachineReference)
    case terminal(MachineReference)
    case files(MachineReference, MachinePlace)
    case recordings(MachineReference)
    case recording(Recording, of: MachineReference)
    case watch
}

// Where a tapped notification or widget leads.
public enum OpenedPlace: Hashable, Sendable {
    case question(QuestionReference)
    // Also of a notification whose question is over or couldn't be read.
    case questions
    case machine(MachineReference)
    case machines

    init(_ link: GlanceLink) {
        self =
            switch link {
            case .question(let question): .question(question)
            case .questions: .questions
            case .machine(let machine): .machine(machine)
            case .machines: .machines
            }
    }
}

extension GlanceLink {
    var macID: String? {
        switch self {
        case .question(let question): question.macID
        case .machine(let machine): machine.macID
        case .questions, .machines: nil
        }
    }
}

// A machine as it is, or one of its snapshots.
public struct CloneSource: Hashable, Sendable, Identifiable {
    public var machine: MachineReference
    public var snapshot: MachineSnapshot?

    public init(_ machine: MachineReference, snapshot: MachineSnapshot? = nil) {
        self.machine = machine
        self.snapshot = snapshot
    }

    public var id: Self { self }
}

// Where one window is, the same at every width.
@Observable
public final class Navigation {
    public enum Row: Hashable, Sendable {
        case tab(AppTab)
        case machine(MachineReference)
    }

    public var tab = AppTab.machines
    // The pages over a machine's own are that machine's.
    public var machine: MachineReference? { didSet { if machine != oldValue { pages[.machines] = nil } } }
    private var pages: [AppTab: [Route]] = [:]
    public var search = ""
    public var isSearching = false
    public var adding: AddMacModel?
    // The machine whose screen covers the window.
    public var fullScreen: MachineReference?
    public var creating: NewMachineModel?
    public var cloning: CloneSource?
    public var renaming: MachineReference?
    public var snapshotting: MachineReference?
    public var growing: MachineReference?

    public init() {}

    // The pages over a place's first one.
    public subscript(pagesOf place: AppTab) -> [Route] {
        get { pages[place] ?? [] }
        set { pages[place] = newValue }
    }

    // Only when the person asks for it: a page never comes up by itself under their fingers.
    public func open(_ question: QuestionReference) { showQuestions([.question(question)]) }

    public func open(_ place: OpenedPlace) {
        switch place {
        case .question(let question): open(question)
        case .questions: showQuestions([])
        case .machine(let machine): showMachines(machine)
        case .machines: showMachines(nil)
        }
    }

    private func showMachines(_ machine: MachineReference?) {
        fullScreen = nil
        tab = .machines
        pages[.machines] = nil
        self.machine = machine
    }

    private func showQuestions(_ pages: [Route]) {
        fullScreen = nil
        tab = .questions
        self[pagesOf: .questions] = pages
    }

    // The Machines tab's list: no row is chosen once its page is left.
    public var listRow: Row? {
        get { machine.map(Row.machine) }
        set { if case .machine(let machine) = newValue { self.machine = machine } else { machine = nil } }
    }

    // The sidebar's list, which always has a page beside it.
    public var sidebarRow: Row? {
        get { tab == .machines ? listRow ?? .tab(.machines) : .tab(tab) }
        set {
            switch newValue {
            case .tab(let tab): self.tab = tab
            case .machine(let machine):
                tab = .machines
                self.machine = machine
            case nil: break
            }
        }
    }

    // The demo's Macs and one's own have nothing in common.
    public func leaveMacs() {
        machine = nil
        pages = [:]
        fullScreen = nil
        search = ""
        (creating, cloning, renaming, snapshotting, growing) = (nil, nil, nil, nil, nil)
    }

    // The page of a machine goes with its Mac.
    public func leaveMachine(ofMacsBut macIDs: Set<String>?) {
        guard let macIDs else { return }
        if let machine, !macIDs.contains(machine.macID) { self.machine = nil }
        if let fullScreen, !macIDs.contains(fullScreen.macID) { self.fullScreen = nil }
    }

    // The Mac's ID and the machine's, both without a space.
    public var savedMachine: String {
        get { machine.map { "\($0.macID) \($0.machineID)" } ?? "" }
        set {
            let parts = newValue.split(separator: " ", maxSplits: 1).map(String.init)
            machine = parts.count == 2 ? MachineReference(macID: parts[0], machineID: parts[1]) : nil
        }
    }
}
