import AppKit
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// What a machine's window shows in the display's place while the machine is paused, and as its content once it stopped,
// failed or was suspended: why, and Start or Resume, which Return presses (ADR-0048). The machine's last screen lies
// behind it under a material, from the top of the window down, so the toolbar and the page are one surface (ADR-0256).
public struct MachineStatePage: View {
    public struct Content: Hashable, Sendable {
        public var symbol: String
        public var title: String
        public var description: String?
        // Start or Resume while the person may: none while the host holds the machine, or a stopped one does not start
        // again from its window.
        public var action: MachineAction?
        // What else helps: the library's view of a failure, or Force Stop of a machine that answers nothing.
        public var other: MachineAction?
        // The Mac's disk has no room for the machine.
        public var offersStorageSettings: Bool
        // A Start from the page waits for the machine to run in a new worker.
        public var isStarting: Bool
        // Why a start waits for a place, with Cancel Start (ADR-0104, ADR-0164).
        public var wait: String?

        // Nil for a machine that starts, runs or shuts down: the display shows then.
        public init?(
            _ report: MachineReport, traits: MachineTraits, machine: String, isStarting: Bool = false,
            wait: StartWait? = nil
        ) {
            let condition = MachineCondition(report, traits: traits)
            let phase = MachineStatus(condition).phase
            let actions = MachineActions(condition)
            action =
                actions.items(in: .stoppedPage).joined().first {
                    $0.action == .start || $0.action == .resume
                }?.action
            offersStorageSettings = false
            switch phase {
            case .paused(let reason):
                title = Self.pausedTitle(reason, machine: machine)
                description = Self.pausedDescription(reason, machine: machine)
                if let reason, !reason.letsTheGuestShutDown, actions.allows(.forceStop) {
                    other = .forceStop
                }
                switch reason {
                case .volumeFull, .volumeLow: offersStorageSettings = true
                default: break
                }
            case .stopped:
                title = String(localized: "“\(machine)” Is Stopped", bundle: .module)
                description =
                    action == nil ? nil : String(localized: "Start it to use it here.", bundle: .module)
            case .failed:
                title = String(localized: "“\(machine)” Failed", bundle: .module)
                description = report.detail
                other = actions.allows(.showInLibrary) ? .showInLibrary : nil
            case .suspended:
                title = String(localized: "“\(machine)” Is Suspended", bundle: .module)
                description =
                    report.detail
                    ?? String(localized: "Your open apps come back when you resume it.", bundle: .module)
            default:
                return nil
            }
            symbol = phase.symbolName
            self.isStarting = isStarting
            // osmatesd words it (ADR-0104).
            self.wait = wait.map { "\($0.description)." }
        }

        private static func pausedTitle(_ reason: PauseReason?, machine: String) -> String {
            switch reason {
            case .volumeFull: String(localized: "The Mac’s Disk Is Full", bundle: .module)
            case .volumeLow: String(localized: "The Mac’s Disk Is Nearly Full", bundle: .module)
            case .tpmStateUnsaved: String(localized: "The TPM Cannot Save Its State", bundle: .module)
            case .hostAsleep: String(localized: "The Mac Is Asleep", bundle: .module)
            case .person, nil: String(localized: "“\(machine)” Is Paused", bundle: .module)
            }
        }

        private static func pausedDescription(_ reason: PauseReason?, machine: String) -> String {
            guard let detail = MachineStatus.pausedDetail(reason) else {
                return String(localized: "It continues where it was when you resume it.", bundle: .module)
            }
            return String(
                localized: "“\(machine)” is paused. \(detail)", bundle: .module,
                comment:
                    "The machine's name, then what it waits for, such as: It continues by itself once the Mac is awake."
            )
        }
    }

    public enum Action: Hashable, Sendable {
        case machine(MachineAction)
        case openStorageSettings
    }

    private let content: Content
    private let screen: CGImage?
    private let perform: (Action) -> Void

    public init(_ content: Content, screen: CGImage? = nil, perform: @escaping (Action) -> Void) {
        self.content = content
        self.screen = screen
        self.perform = perform
    }

    // In a window too short for it, down to the smallest a machine's window takes, the page scrolls.
    public var body: some View {
        ViewThatFits(in: .vertical) {
            page
            // containerRelativeFrame here widens the scroll view on every layout pass while scroll bars always show.
            ScrollView { page }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            MachineBackdrop(screen: screen)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("machine-page")
    }

    private var page: some View {
        VStack(spacing: 20) {
            // The machine's own screen says which machine it is.
            if screen == nil {
                Image(systemName: content.symbol)
                    .font(.largeTitle)
                    .imageScale(.large)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            VStack(spacing: 6) {
                Text(verbatim: content.title)
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                let lines = [content.description, content.wait].compactMap(\.self)
                if !lines.isEmpty {
                    Text(verbatim: lines.joined(separator: "\n"))
                        .font(.title3)
                        // The secondary color is too faint over a dark screen in a light window.
                        .foregroundStyle(screen == nil ? .secondary : .primary)
                        .textSelection(.enabled)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 520)
            actions
        }
        .frame(maxWidth: .infinity)
        .scenePadding()
    }

    @ViewBuilder
    private var actions: some View {
        if content.wait != nil || content.action != nil || content.other != nil || content.offersStorageSettings {
            GlassEffectContainer {
                ButtonRow(alignment: .center) {
                    if content.wait != nil {
                        Button(MachineAction.cancelStart.title) { perform(.machine(.cancelStart)) }
                            .buttonStyle(.glass)
                            .accessibilityIdentifier("page.cancelStart")
                    } else {
                        if let other = content.other {
                            Button(other.title) { perform(.machine(other)) }
                                .buttonStyle(.glass)
                                .disabled(content.isStarting)
                                .accessibilityIdentifier("page.\(other.rawValue)")
                        }
                        if content.offersStorageSettings {
                            Button(String(localized: "Open Storage Settings", bundle: .module)) {
                                perform(.openStorageSettings)
                            }
                            .buttonStyle(.glass)
                            .accessibilityIdentifier("page.storageSettings")
                        }
                        if let action = content.action {
                            Button(action.title) { perform(.machine(action)) }
                                .buttonStyle(.glassProminent)
                                .keyboardShortcut(.defaultAction)
                                .disabled(content.isStarting)
                                .accessibilityIdentifier("page.\(action.rawValue)")
                        }
                    }
                }
            }
            .controlSize(.extraLarge)
        }
        if content.isStarting {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel(Text("Starting", bundle: .module))
        }
    }

    // The window keeps its frame, the page filling the display's place whatever its own size, and its own
    // title, subtitle and toolbar, which SwiftUI would otherwise take over as the window's content.
    @MainActor
    public static func hostingView(_ page: MachineStatePage) -> NSHostingView<MachineStatePage> {
        let view = NSHostingView(rootView: page)
        view.sizingOptions = []
        view.sceneBridgingOptions = []
        return view
    }
}

// A machine's last screen under a material, to the window's edges and under its toolbar; without one, the window's own
// background (ADR-0256).
struct MachineBackdrop: View {
    let screen: CGImage?

    var body: some View {
        Group {
            if let screen {
                Color.clear
                    .overlay {
                        Image(decorative: screen, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    }
                    .clipped()
                    .overlay(.regularMaterial)
            } else {
                Rectangle().fill(.windowBackground)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
