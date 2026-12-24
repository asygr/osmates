import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import Observation

// The app on an Apple Watch. Its iPhone gives it the Macs, and it talks to them with keys of its own.
@Observable
public final class WatchAppModel {
    static let refreshLimit = Duration.seconds(12)

    public let own: LibraryModel
    public private(set) var demo: LibraryModel?
    public private(set) var keyFailure: KeyFailure?
    // What a complication that was tapped is about, until the window shows it.
    public var opened: GlanceLink?
    private let phone: any PhoneLinking
    private let introduce: () async throws(KeyFailure) -> WatchIntroduction
    private let glances: GlanceKeeper?
    private let makeDemo: () throws -> QuestionDesk
    private let clock: any Clock<Duration>
    private var follower: Task<Void, Never>?

    public init(
        desk: QuestionDesk, phone: any PhoneLinking, glances: GlanceKeeper?,
        clock: any Clock<Duration> = ContinuousClock(),
        introduce: @escaping () async throws(KeyFailure) -> WatchIntroduction,
        makeDemo: @escaping () throws -> QuestionDesk
    ) {
        own = LibraryModel(desk: desk, shells: NoShells())
        self.phone = phone
        self.introduce = introduce
        self.glances = glances
        self.clock = clock
        self.makeDemo = makeDemo
        own.changed = { [weak self] in self?.showGlance() }
    }

    public var library: LibraryModel { demo ?? own }
    public var isDemo: Bool { demo != nil }

    public func start() {
        guard follower == nil else { return }
        own.start()
        follower = Task { [weak self] in await self?.follow() }
    }

    private func follow() async {
        let watch: WatchIntroduction
        do throws(KeyFailure) {
            watch = try await introduce()
        } catch {
            keyFailure = error
            // Before the first unlock there are none to read. The next start of the app tries again.
            follower = nil
            return
        }
        keyFailure = nil
        // The system keeps it for the iPhone, and tries again by itself.
        try? await phone.introduce(watch)
        // The kept list is read before another one takes its place.
        while own.contents == .loading {
            guard (try? await Task.sleep(for: .milliseconds(20))) != nil else { return }
        }
        for await macs in phone.macs() where macs.watchID == watch.id { await own.library.replace(with: macs.macs) }
    }

    private func showGlance() {
        let library = library
        Task { [glances] in await glances?.show(library) }
    }

    public func open(_ link: GlanceLink) {
        if isDemo, let mac = link.macID, demo?.mac(mac) == nil { leaveDemo() }
        opened = link
    }

    public func startDemo() {
        guard demo == nil, let desk = try? makeDemo() else { return }
        let model = LibraryModel(desk: desk, shells: NoShells())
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

    public func enterForeground() async {
        await own.enterForeground()
        await demo?.enterForeground()
    }

    public func enterBackground() async {
        await glances?.show(library)
        await own.enterBackground()
        await demo?.enterBackground()
    }

    // In the few seconds the system gives now and then, for the complications.
    public func refresh() async {
        start()
        await enterForeground()
        let end = Date.now.addingTimeInterval(Double(Self.refreshLimit.components.seconds))
        while Date.now < end, !Task.isCancelled, !own.isSettled { try? await clock.sleep(for: .milliseconds(100)) }
        await enterBackground()
    }
}

extension LibraryModel {
    // Every Mac said what it has, or that it can't be reached.
    fileprivate var isSettled: Bool {
        contents != .loading && macs.allSatisfy { $0.isCurrent || $0.state.failure != nil }
    }
}

// The Watch has no terminal.
public struct NoShells: ShellOpening {
    public init() {}

    public func publicKey() async throws(KeyFailure) -> String { throw .unavailable }
    public func open(_ route: TerminalRoute, size: TerminalSize) async throws(ShellFailure) -> any Shell {
        throw .failed
    }
}
