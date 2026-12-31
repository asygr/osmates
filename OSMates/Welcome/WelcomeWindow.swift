import AppKit
import OSMatesApplication
import OSMatesDomain
import OSMatesInterface
import OSMatesLanguageModel
import OSMatesPresentation
import SwiftUI

// The Welcome window's scene content with what only the app has: the site's links, New Machine and Collect
// Diagnostics as sheets on the window, Settings > Account, an agent's question and the library, which Done and the
// window's close open on the first machine (ADR-0236).
struct WelcomeWindow: View {
    @Environment(WelcomeWindowModel.self) private var model
    @Environment(LibraryModel.self) private var library
    @Environment(LibraryNavigation.self) private var navigation
    @Environment(SettingsNavigation.self) private var settings
    @Environment(AgentQuestions.self) private var questions
    @Environment(UpdateModel.self) private var update
    @Environment(SoftwareUpdater.self) private var updater
    @Environment(\.diagnostics) private var diagnostics
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var journey: WelcomeJourney?

    var body: some View {
        Group {
            // A window shown again keeps its views; each opening's journey gets pages and tasks of its own.
            if let journey {
                WelcomeWindowView(journey: journey, handlers: handlers)
                    .task { await journey.begin() }
                    .task { await journey.run() }
                    .id(ObjectIdentifier(journey))
            }
        }
        .toolbar(removing: .title)
        .windowMinimizeBehavior(.disabled)
        .windowResizeAnchor(.topLeading)
        .sheet(item: Bindable(model).sheet) { sheet in
            switch sheet {
            case .otherSystems(let file):
                WelcomeCreatorSheet(file: file)
            case .customize(let creator):
                CreatorSettingsSheet(creator: creator, host: .app(for: creator)) { model.sheet = nil }
                    .presentationSizing(.fitted)
            case .diagnostics(let model):
                DiagnosticsView(model: model)
            }
        }
        .background(WelcomeWindowReader { closed() })
        .onAppear {
            journey = model.journeyForWindow()
        }
        // The library holds the update's sheet; the welcome waits behind it until the update relaunches the app.
        .onChange(of: update.isSheetShown, initial: true) { _, shown in
            if shown {
                openWindow(id: OSMatesApp.libraryWindow)
            }
        }
    }

    private var handlers: WelcomeHandlers {
        WelcomeHandlers(
            appIcon: NSApp.applicationIconImage, privacyPolicy: HelpCommands.privacyPolicy,
            termsOfService: HelpCommands.termsOfService, updatesItself: updater.isAvailable, isBeta: updater.isBeta,
            opened: { ChosenFiles.opened($0, as: $1) },
            otherSystems: { model.sheet = .otherSystems($0) },
            customize: { model.sheet = .customize($0) },
            collectDiagnostics: {
                if let diagnostics {
                    model.sheet = .diagnostics(diagnostics.model(machine: nil))
                }
            },
            manageMacs: { settings.showAccount(signingIn: false, with: openWindow) },
            showInLibrary: { name in
                openWindow(id: OSMatesApp.libraryWindow)
                select(name)
            },
            answer: { questions.show($0.id) },
            finished: { _ in dismissWindow(id: WelcomeWindowModel.windowID) })
    }

    private func closed() {
        model.windowClosed(
            openLibrary: { openWindow(id: OSMatesApp.libraryWindow) }, select: { exit in select(exit.selection) })
    }

    private func select(_ name: String?) {
        guard let name, let item = library.items.first(where: { $0.name == name }) else { return }
        navigation.show(machine: item.id)
    }
}

// New Machine on the welcome window, for Other Systems… or a dropped file; what it creates becomes the first machine.
private struct WelcomeCreatorSheet: View {
    let file: URL?
    @Environment(WelcomeWindowModel.self) private var model
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var made: MachineCreatorModel?
    @State private var assistant: SetupAssistantModel?
    @State private var waiting: OpenedFile?

    var body: some View {
        Group {
            if let shown = made {
                MachineCreatorView(
                    creator: shown, host: .app(for: shown), waitingFile: waiting?.name, dropped: { waiting = $0 },
                    assistant: assistant
                ) { job in
                    if let journey = model.journey {
                        Task { await journey.machine.adopt(job, from: shown) }
                    } else {
                        Task { await library.handOff(job, from: shown) }
                    }
                    dismiss()
                } cancel: {
                    dismiss()
                } madeFromTemplate: { machine in
                    let starts = shown.startsWhenReady
                    Task { await library.madeFromTemplate(machine, starts: starts) }
                    dismiss()
                }
                .interactiveDismissDisabled(shown.isCreating)
                .opens(waiting, with: shown) { waiting = nil }
            } else {
                ProgressView()
                    .accessibilityLabel(Text("Loading Systems"))
                    .frame(
                        minWidth: MachineCreatorView.minimumSize.width, idealWidth: MachineCreatorView.idealSize.width,
                        minHeight: MachineCreatorView.minimumSize.height,
                        idealHeight: MachineCreatorView.idealSize.height)
            }
        }
        .presentationSizing(.fitted)
        .task {
            guard made == nil,
                let new = library.makeCreator(
                    defaultUser: GuestUserName.suggested(from: NSUserName()), availableKeys: PublicKeys.available())
            else { return }
            waiting = file.map { ChosenFiles.opened($0) }
            made = new
            assistant = SetupAssistantModel(drafter: SystemLanguageModelDrafter())
            await new.load()
        }
        .onChange(of: library.nameIndex) { _, index in made?.taken = index }
    }
}

// The window's own close, whatever closes it: the close button, Command-W or Done. A quit closes nothing here.
// A taller page grows the window down, so it moves up to keep its buttons above the Dock.
private struct WelcomeWindowReader: NSViewRepresentable {
    let closed: @MainActor () -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.closed = closed
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.closed = closed
    }

    final class ReaderView: NSView {
        var closed: (@MainActor () -> Void)?
        private var observers: [any NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers = []
            guard let window else { return }
            observers = [
                NotificationCenter.default.addObserver(
                    forName: NSWindow.willCloseNotification, object: window, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.closed?() }
                },
                NotificationCenter.default.addObserver(
                    forName: NSWindow.didResizeNotification, object: window, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.keepAboveTheDock() }
                },
            ]
        }

        private func keepAboveTheDock() {
            guard let window, let area = window.screen?.visibleFrame, window.frame.minY < area.minY else { return }
            window.setFrameOrigin(NSPoint(x: window.frame.minX, y: area.minY))
        }
    }
}
