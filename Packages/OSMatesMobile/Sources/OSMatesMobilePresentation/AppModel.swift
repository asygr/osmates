import OSMatesMobileApplication
import OSMatesMobileDomain
import Observation

@Observable
public final class AppModel {
    // The Macs of this device. They stay connected beside the demo.
    public let own: LibraryModel
    public private(set) var demo: LibraryModel?
    // What a notification or a widget the person tapped is about, until a window shows it.
    public var opened: OpenedPlace?
    private let makeDemo: () throws -> (QuestionDesk, any ShellOpening)
    private let service: any PairingService
    private let device: DeviceDescription
    let hasPasscode: () -> Bool
    // Nil where there is no Apple Watch to speak of.
    public let watch: WatchModel?
    private let glances: GlanceKeeper?

    public init(
        desk: QuestionDesk, shells: any ShellOpening, service: any PairingService, device: DeviceDescription,
        hasPasscode: @escaping () -> Bool, glances: GlanceKeeper? = nil, watch: WatchPairing? = nil,
        makeDemo: @escaping () throws -> (QuestionDesk, any ShellOpening)
    ) {
        own = LibraryModel(desk: desk, shells: shells)
        self.glances = glances
        self.watch = watch.map { WatchModel($0) }
        self.service = service
        self.device = device
        self.hasPasscode = hasPasscode
        self.makeDemo = makeDemo
        own.changed = { [weak self] in
            self?.watch?.follow()
            self?.showGlance()
        }
    }

    private func showGlance() {
        let library = library
        Task { [glances] in await glances?.show(library) }
    }

    public var library: LibraryModel { demo ?? own }
    public var isDemo: Bool { demo != nil }

    public func start() {
        own.start()
        watch?.start()
    }

    // A notification's button started the app without a window. No Mac is connected then but the one that gets the answer.
    public func startInBackground() async {
        await own.enterBackground()
        own.start()
    }

    // `token` is nil when the notification's words couldn't be opened or its question is over.
    public func open(notification token: String?) async {
        leaveDemo()
        start()
        guard let token, let question = await own.questions.open(token: token) else {
            opened = .questions
            return
        }
        opened = .question(question)
    }

    public func open(_ link: GlanceLink) {
        if isDemo, let mac = link.macID, demo?.mac(mac) == nil { leaveDemo() }
        opened = OpenedPlace(link)
    }

    public func startDemo() {
        guard demo == nil, let (desk, shells) = try? makeDemo() else { return }
        let model = LibraryModel(desk: desk, shells: shells)
        model.changed = { [weak self] in self?.showGlance() }
        demo = model
        model.start()
    }

    public func leaveDemo() {
        guard let old = demo else { return }
        demo = nil
        showGlance()
        Task { await old.stop() }
    }

    // Always for a real Mac.
    public func addMac() -> AddMacModel {
        AddMacModel(service: service) { [service, device, library = own.library] in
            MacPairing(service: service, library: library, device: device)
        }
    }

    // Nil while no Mac can make one. It begins with the Mac of the chosen machine.
    public func newMachine(beside machine: MachineReference?) -> NewMachineModel? {
        let macs = library.macs.filter { $0.state.isConnected && $0.can(.createMachines) }
        return (macs.first { $0.id == machine?.macID } ?? macs.first).map { NewMachineModel(on: $0.id, in: library) }
    }

    public var canMakeMachine: Bool {
        library.macs.contains { $0.state.isConnected && $0.can(.createMachines) }
    }

    // Nil once the Mac is gone.
    public func allowAgain(_ macID: String) -> AllowAgainModel? {
        guard let mac = library.mac(macID)?.mac else { return nil }
        return AllowAgainModel(mac: mac) { [service, device, library = library.library] in
            MacPairing(service: service, library: library, device: device)
        }
    }

    // Once nothing would be lost by leaving the Macs, or the caller is cancelled.
    public func finishWork() async {
        while own.isWorking || demo?.isWorking == true,
            (try? await Task.sleep(for: .milliseconds(250))) != nil
        {}
    }

    public func enterBackground() async {
        await glances?.show(library)
        await own.enterBackground()
        await demo?.enterBackground()
    }

    public func enterForeground() async {
        await own.enterForeground()
        await demo?.enterForeground()
    }
}
