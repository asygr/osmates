#if DEBUG
    import Foundation
    import OSMatesMobileApplication
    import OSMatesMobileClient
    import OSMatesMobileDemo
    import OSMatesMobileDomain
    import OSMatesMobilePresentation
    import OSMatesScreenViewer
    import OSMatesScreenWire
    import Synchronization
    import UIKit

    // A state that is hard to reach, for looking at it and for the UI tests: `-scene offline` as a launch argument.
    enum StagedScene: String, CaseIterable {
        case empty, demo, loading, noMachines, unreadable, severalMacs
        case stale, unreachable, vpnNeeded, noNetwork, localNetworkOff, removed, maybeRemoved, updateMac, updateApp
        case keysGone, refusedByMac
        case connecting, search, searchWithoutMatch, machineKinds
        case machine, machineOff, machineStale, machineConnecting, machineSecure, machineGone, machineUnreachable
        case screen, screenControl, screenTyping, screenHidden, screenFull, screenWindows, screenConnecting
        case screenReconnecting, screenStalled, screenStalledTyping, screenInput, screenControlEnded, screenInputLost,
            screenLocked, screenAsleep
        case screenMacAway, screenOff, screenTooMany, screenGone
        case addMac, address, scanner, scannerOtherCode, cameraOff, cameraMissing, asking, digitsFromCode,
            digitsFromAddress
        case pairingRefused, pairingExpired, pairingUnreachable, pairingStopped, pairingLocalNetworkOff, added
        case pairingBusy, pairingClosed, pairingNotAnAddress, pairingOtherComputer, pairingNotSaved
        case settings, settingsDemo, macSettings, macSettingsOffline, about, licenses, license
        case macRemoval, macRemovedHere, macNotRemoved
        case creating, creationStopped, stopCreating, removeCreation, newMachine, cloneMachine, cloneSnapshot,
            cloneNewTPM,
            renameMachine
        case machineBusy, machineFailed, machineStopping, machineSuspended
        case deleteMachine, deleteRunning, forceStop, startFromDisk, undoSession, orderRefused, orderNotAnswered
        case confirming, noPasscode, allowAgain
        case snapshots, snapshotsEmpty, takeSnapshot, takeSnapshotOff, snapshot, revertSnapshot, deleteSnapshot
        case activity, activityEmpty, machineSettings, machineSettingsOff, growDisk
        case snapshotsStale, snapshotStale, activityStale, machineSettingsStale
        case questions, questionsEmpty, questionsNoMac, questionsOffer, questionsUnreachable, questionsEarlier
        case questionUseMachine, questionUseAgain, questionCreateMachines, questionCopyFile, questionReadFile,
            questionDeleteMachine, questionForwardPort, questionReachAddress, questionLaterKind
        case questionConfirming, questionNoPasscode, questionSending, questionSent, questionUnconfirmed,
            questionNotSent, questionRefused, questionOffline, questionNotFound
        case questionAllowed, questionDenied, questionAllowedElsewhere, questionDeniedOnMac, questionWithdrawn,
            questionReplaced, questionExpired, questionTimeUp
        case screenQuestion
        case recordings, recordingsEmpty, recordingsOff, recordingsStale
        case recording, recordingPictures, recordingLost
        case watchNone, watchNoApp, watchNotOpened, watchReady, watchOn, watchMacAway
        case files, filesEmpty, filesLoading, filesFailed, filesGone, filesNoAgent, filesNotSignedIn, filesMachineOff,
            filesStale
        case filesSending, filesGetting, filesTransferFailed, filesArrived
        case terminal, terminalConnecting, terminalFailed, terminalNoAgent, terminalSSHOff, terminalMachineOff,
            terminalNewKeys, terminalLost, terminalMacAway
        case notificationsOn, notificationsOff, notificationsDenied, notificationsNoAccount, notificationsRestricted,
            notificationsUnavailable, notificationsNotInBuild, notificationsMacProblem, notificationsMacNotTold,
            notificationsNotTurnedOn, notificationsNotTurnedOff

        static let current: StagedScene? = {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-scene"), arguments.indices.contains(index + 1) else {
                return nil
            }
            return StagedScene(rawValue: arguments[index + 1])
        }()

        var camera: ScanCodeView.Camera? {
            switch self {
            // The simulator has no camera, so the page is empty behind the hint.
            case .scanner, .scannerOtherCode: .ready
            case .cameraOff: .off
            case .cameraMissing: .missing
            default: nil
            }
        }

        // MARK: - Macs

        private enum Connection {
            case demo, waiting
            // It connects once, then fails or never answers.
            case dropped(MacFailure?)
            case failed(MacFailure)
        }

        private var isAway: Bool { if case .failed = connection { true } else { false } }

        private var connection: Connection {
            switch self {
            case .loading: .waiting
            case .filesStale, .terminalMacAway, .stale, .machineStale, .snapshotsStale, .snapshotStale, .activityStale,
                .machineSettingsStale,
                .screenMacAway, .questionSending, .questionSent, .questionUnconfirmed, .questionNotSent,
                .questionOffline, .questionTimeUp, .questionsUnreachable, .recordingsStale, .watchMacAway:
                .dropped(.unreachable)
            case .connecting, .machineConnecting, .screenConnecting, .screenReconnecting: .dropped(nil)
            case .unreachable, .vpnNeeded, .macSettingsOffline, .machineUnreachable, .macRemovedHere,
                .notificationsMacNotTold:
                .failed(.unreachable)
            case .noNetwork: .failed(.noNetwork)
            case .localNetworkOff: .failed(.localNetworkDenied)
            case .removed: .failed(.removed)
            case .maybeRemoved: .failed(.maybeRemoved)
            case .updateMac: .failed(.macTooOld)
            case .updateApp: .failed(.appTooOld)
            case .keysGone: .failed(.keys(.lost))
            case .refusedByMac:
                .failed(
                    .refused(
                        MacProblem(
                            code: "turnedOff", title: "This Network is off in Settings > Remote on this Mac.")))
            default: .demo
            }
        }

        private var hasMacs: Bool {
            switch self {
            case .empty, .demo, .settingsDemo, .unreadable, .questionsNoMac: false
            default: camera == nil && pairing == nil && self != .addMac && self != .address
            }
        }

        @MainActor static var mac: DemoMac?

        @MainActor func model(device: DeviceDescription, agent: UserAgent) -> AppModel {
            var macs: [PairedMac] = []
            var connectors: [String: StagedConnector] = [:]
            let names = self == .severalMacs ? ["Mac Studio", "MacBook Pro"] : ["Mac Studio"]
            for name in hasMacs ? names : [] {
                guard
                    let mac = try? DemoMac(
                        name: name, agent: agent, pace: pace,
                        confirm: { [self] in
                            if self == .noPasscode || self == .allowAgain || self == .questionNoPasscode {
                                throw MacFailure.cannotConfirm
                            }
                            if rawValue.hasPrefix("watch") { return }
                            try await Composition.confirmForDemo($0)
                        })
                else { continue }
                Self.mac = mac
                stage(mac)
                var paired = mac.paired
                paired.lastAddress = MacAddress(
                    host: self == .vpnNeeded ? "studio.tail1234.ts.net" : "mac-studio.local",
                    kind: self == .vpnNeeded ? .tailnetName : .localName)
                paired.appVersion = "0.9.0"
                if self == .noMachines { mac.empty() }
                if self == .machineKinds {
                    mac.mac.api.change("server") { $0.summary.isTemplate = true }
                    mac.mac.api.change("windows") { $0.summary.isTemporary = true }
                }
                macs.append(paired)
                connectors[paired.id] = StagedConnector(
                    mac: mac, connection: name == names[0] ? connection : .failed(.unreachable), pageRead: pageRead,
                    lasts: .seconds(isScreen && self != .screenConnecting ? 4 : 1))
            }
            let store: any MacStore =
                switch self {
                case .unreadable: UnreadableStore()
                case .macNotRemoved: FullStore(macs: macs)
                default: DemoStore(macs)
                }
            let library = MacLibrary(store: store, connector: StagedConnectors(byMac: connectors), paths: NoPaths())
            return AppModel(
                desk: desk(library, of: Self.mac), shells: Self.mac?.shells ?? NoShells(),
                service: StagedPairing(outcome: pairing ?? .waiting), device: device,
                hasPasscode: { self != .noPasscode && self != .questionNoPasscode },
                watch: watchLink.map { WatchPairing(link: $0, library: library) },
                makeDemo: { try Composition.demo(agent: agent) })
        }

        // Slow where the picture is of work under way.
        private var pace: Duration {
            switch self {
            case .creating, .stopCreating, .machineBusy, .machineStopping: .seconds(1)
            default: .milliseconds(5)
            }
        }

        // What the Mac has to be asked for before a connection drops, so that the page shows something.
        private var pageRead: String {
            switch self {
            case .snapshotsStale, .snapshotStale: "/snapshots"
            case .activityStale: "/activity"
            case .recordingsStale: "/recordings"
            case .filesStale: "/files"
            case .terminalMacAway: "/terminals"
            case .machineSettingsStale: "/settings"
            case _ where isAboutQuestions: "/questions"
            default: "/machines"
            }
        }

        private func stage(_ mac: DemoMac) {
            switch self {
            case .creationStopped, .removeCreation: mac.failNextCreation()
            case .machineFailed: mac.failNextSuspend()
            case .notificationsMacProblem: mac.refuseNotifications()
            case .recordingsEmpty: mac.forgetRecordings(isRecording: true)
            case .recordingsOff: mac.forgetRecordings(isRecording: false)
            case .recordingLost: mac.loseRecordedMedia()
            case _ where isInGuest: stageGuest(mac)
            default: stageQuestions(mac)
            }
        }

        private struct StagedConnectors: MacConnecting {
            var byMac: [String: StagedConnector]

            func connect(to mac: PairedMac) async throws(MacFailure) -> MacConnection {
                guard let connector = byMac[mac.id] else { throw .unreachable }
                return try await connector.connect(to: mac)
            }
        }

        private final class StagedConnector: MacConnecting {
            private let mac: DemoMac
            private let connection: Connection
            private let pageRead: String
            private let lasts: Duration
            private let count = Mutex(0)

            init(mac: DemoMac, connection: Connection, pageRead: String, lasts: Duration) {
                self.mac = mac
                self.connection = connection
                self.pageRead = pageRead
                self.lasts = lasts
            }

            func connect(to paired: PairedMac) async throws(MacFailure) -> MacConnection {
                let count = count.withLock { count in
                    count += 1
                    return count
                }
                switch connection {
                case .demo: break
                case .waiting: return try await never()
                case .failed(let failure): throw failure
                case .dropped(let failure):
                    guard count == 1 else {
                        guard let failure else { return try await never() }
                        throw failure
                    }
                    Task { [mac, pageRead, lasts] in
                        while !mac.wasAsked(for: pageRead) { try? await Task.sleep(for: .milliseconds(50)) }
                        try? await Task.sleep(for: lasts)
                        mac.mac.api.events.cut()
                    }
                }
                return try await mac.connect(to: paired)
            }

            private func never() async throws(MacFailure) -> MacConnection {
                try? await Task.sleep(for: .seconds(3600))
                throw .unreachable
            }
        }

        private struct NoShells: ShellOpening {
            func publicKey() async throws(KeyFailure) -> String { throw .unavailable }
            func open(_ route: TerminalRoute, size: TerminalSize) async throws(ShellFailure) -> any Shell {
                throw .failed
            }
        }

        private struct UnreadableStore: MacStore {
            func load() async throws -> [PairedMac] { throw CocoaError(.fileReadCorruptFile) }
            func save(_ macs: [PairedMac]) async throws {}
        }

        private struct FullStore: MacStore {
            var macs: [PairedMac]

            func load() async throws -> [PairedMac] { macs }
            func save(_ macs: [PairedMac]) async throws { throw CocoaError(.fileWriteOutOfSpace) }
        }

        // MARK: - Pairing

        private enum Outcome {
            case waiting, digits, added
            case failed(PairingFailure)
            case failedAfterDigits(PairingFailure)
        }

        private var pairing: Outcome? {
            switch self {
            case .asking: .waiting
            case .digitsFromCode, .digitsFromAddress, .pairingStopped: .digits
            case .pairingRefused: .failedAfterDigits(.refused)
            case .pairingExpired: .failed(.codeOutOfDate)
            case .pairingUnreachable: .failed(.mac(.unreachable))
            case .pairingLocalNetworkOff: .failed(.mac(.localNetworkDenied))
            case .pairingBusy: .failed(.busy)
            case .pairingClosed: .failed(.closed)
            case .pairingOtherComputer: .failed(.mac(.otherComputer))
            case .pairingNotSaved: .failedAfterDigits(.notSaved)
            // Asks nobody.
            case .pairingNotAnAddress, .scannerOtherCode: .waiting
            case .added: .added
            default: nil
            }
        }

        private struct StagedPairing: PairingService, PairingConversation {
            var outcome: Outcome
            let digits = "642338"

            func code(in text: String) throws(PairingFailure) -> ScannedCode {
                guard text == "code" else { throw .notAPairingCode }
                return ScannedCode(
                    name: "Mac Studio", pin: KeyPin(sha256: Data()), secret: Data(),
                    addresses: [MacAddress(host: "mac-studio.local")])
            }

            func ask(
                _ target: PairingTarget, as device: DeviceDescription, isFirst: Bool
            ) async throws(PairingFailure) -> any PairingConversation {
                switch outcome {
                case .waiting: try? await Task.sleep(for: .seconds(3600))
                case .failed(let failure): throw failure
                case .digits, .added, .failedAfterDigits: break
                }
                return self
            }

            func allowed() async throws(PairingFailure) -> PairedMac {
                switch outcome {
                case .added:
                    return PairedMac(
                        id: "studio", deviceID: "phone", name: "Mac Studio", pin: KeyPin(sha256: Data()),
                        signingKey: Data(),
                        sealingKey: Data(), addresses: [])
                case .failedAfterDigits(let failure): throw failure
                case .waiting, .digits, .failed:
                    try? await Task.sleep(for: .seconds(3600))
                    throw .expired
                }
            }

            func cancel() async {}
            func close() {}
        }

        // MARK: - Where the window is

        @MainActor func open(_ navigation: Navigation, _ app: AppModel, _ actions: ActionModel) {
            switch self {
            case .demo: app.startDemo()
            case .settings, .settingsDemo:
                navigation.tab = .settings
                if self == .settingsDemo { app.startDemo() }
            case .about, .licenses, .license:
                navigation.tab = .settings
                navigation[pagesOf: .settings] = [.about]
                if self != .about { navigation[pagesOf: .settings].append(.licenses) }
                if self == .license { navigation[pagesOf: .settings].append(.license("BoringSSL")) }
            case .search, .searchWithoutMatch: navigation.search = self == .search ? "ubuntu" : "fedora"
            case .machine, .machineOff, .machineStale, .machineConnecting, .machineSecure, .machineGone,
                .machineUnreachable, .macSettings, .macSettingsOffline, .macRemoval, .macRemovedHere, .macNotRemoved:
                Task { await openMac(navigation, app) }
            case _ where isScreen: Task { await openMac(navigation, app) }
            case _ where isAboutQuestions: Task { await openQuestions(navigation, app) }
            case .notificationsOn, .notificationsOff, .notificationsDenied, .notificationsNoAccount,
                .notificationsRestricted, .notificationsUnavailable, .notificationsNotInBuild,
                .notificationsMacProblem, .notificationsMacNotTold, .notificationsNotTurnedOn,
                .notificationsNotTurnedOff:
                navigation.tab = .settings
                navigation[pagesOf: .settings] = [.notifications]
            case .watchNone, .watchNoApp, .watchNotOpened, .watchReady, .watchOn, .watchMacAway:
                Task { await openWatch(navigation, app) }
            case .addMac: navigation.adding = app.addMac()
            case .scanner, .scannerOtherCode, .cameraOff, .cameraMissing:
                let model = app.addMac()
                navigation.adding = model
                model.entries = [.code]
                if self == .scannerOtherCode { model.scanned("https://osmates.com") }
            case .address, .digitsFromAddress, .pairingStopped, .pairingNotAnAddress:
                let model = app.addMac()
                navigation.adding = model
                model.entries = [.address]
                model.address = self == .pairingNotAnAddress ? "https://mac-studio" : "mac-studio.local"
                if self != .address { model.connect() }
                if self == .pairingStopped {
                    Task {
                        try? await Task.sleep(for: .seconds(1))
                        model.otherDigits()
                    }
                }
            case .asking, .digitsFromCode, .pairingRefused, .pairingExpired, .pairingUnreachable,
                .pairingLocalNetworkOff, .pairingBusy, .pairingClosed, .pairingOtherComputer, .pairingNotSaved, .added:
                let model = app.addMac()
                navigation.adding = model
                model.entries = [.code]
                model.scanned("code")
            case _ where isInGuest: Task { await openWork(navigation, app, actions) }
            case .creating, .creationStopped, .stopCreating, .removeCreation, .newMachine, .cloneMachine,
                .cloneSnapshot, .cloneNewTPM,
                .renameMachine, .machineBusy, .machineFailed, .machineStopping, .machineSuspended, .deleteMachine,
                .deleteRunning, .forceStop, .startFromDisk, .undoSession, .orderRefused, .orderNotAnswered, .confirming,
                .noPasscode,
                .allowAgain, .snapshots, .snapshotsEmpty, .takeSnapshot, .takeSnapshotOff, .snapshot, .revertSnapshot,
                .deleteSnapshot, .activity, .activityEmpty, .machineSettings, .machineSettingsOff, .growDisk,
                .snapshotsStale, .snapshotStale, .activityStale, .machineSettingsStale, .recordings, .recordingsEmpty,
                .recordingsOff, .recordingsStale, .recording, .recordingPictures, .recordingLost:
                Task { await openWork(navigation, app, actions) }
            default: break
            }
        }

        // MARK: - A machine's screen

        private var isScreen: Bool { rawValue.hasPrefix("screen") }

        @MainActor private func openScreen(of macID: String, _ navigation: Navigation) async {
            let machine = MachineReference(macID: macID, machineID: self == .screenWindows ? "windows" : "ubuntu")
            navigation.machine = machine
            // Its connection is lost by then.
            if self == .screenConnecting { try? await Task.sleep(for: .seconds(2)) }
            if UIDevice.current.userInterfaceIdiom == .pad, self != .screenFull {
                navigation[pagesOf: .machines] = [.screen(machine)]
            } else {
                navigation.fullScreen = machine
            }
        }

        @MainActor func stage(_ controls: ScreenControls) async {
            guard isScreen, let api = Self.mac?.mac.api else { return }
            let (model, id) = (controls.model, controls.model.reference.machineID)
            func wait(_ isTrue: () -> Bool) async {
                while !isTrue(), (try? await Task.sleep(for: .milliseconds(50))) != nil {}
            }
            if self == .screenConnecting { return }
            await wait { model.viewer.hasPicture }
            let screen = api.screens.screen(of: id)
            let controlled: [StagedScene] = [
                .screenControl, .screenTyping, .screenHidden, .screenControlEnded, .screenInputLost, .screenInput,
                .screenStalledTyping,
            ]
            if controlled.contains(self) {
                await model.takeControl()
                await wait { model.isInControl }
            }
            switch self {
            case .screenTyping:
                controls.isTyping = true
                model.toggle(KeyUsage.control)
                model.viewer.type(ScreenInput.typing("git status"))
            case .screenHidden: controls.areShown = false
            case .screenWindows:
                await wait { model.isInControl }
                model.viewer.movePointer(to: CGPoint(x: 900, y: 700))
            case .screenReconnecting, .screenMacAway:
                await wait { model.wake.isConnected == false }
                screen?.end(nil)
            case .screenStalled: screen?.set(stuck: true)
            case .screenStalledTyping:
                controls.isTyping = true
                try? await Task.sleep(for: .seconds(2))
                screen?.set(stuck: true)
            case .screenControlEnded:
                try? await Task.sleep(for: .seconds(2))
                api.change(id) { $0.summary.agent?.isPaused = false }
            case .screenInputLost:
                screen?.set(answersInput: false)
                model.viewer.press([KeyUsage.return])
                screen?.end(nil)
            case .screenLocked: screen?.set(noPicture: NoPicture.locked.rawValue)
            case .screenAsleep: screen?.set(noPicture: NoPicture.displayAsleep.rawValue)
            case .screenOff: api.change(id) { $0.summary.state = .init(.off) }
            case .screenTooMany: screen?.end(.tooManyViewers)
            case .screenQuestion: Self.mac?.ask(.copyFile)
            case .screenGone: api.removeMachine(id)
            default: break
            }
        }

        // The machine a page of work is about.
        private var workMachine: String? {
            switch self {
            case .creating, .creationStopped, .stopCreating, .removeCreation, .newMachine: nil
            case .cloneNewTPM, .deleteRunning, .machineStopping, .terminalSSHOff: "windows"
            case .deleteMachine, .growDisk, .machineSettingsOff, .machineSettingsStale, .snapshotsEmpty, .activityEmpty,
                .takeSnapshotOff,
                .noPasscode, .allowAgain, .filesMachineOff, .terminalMachineOff:
                "server"
            case .startFromDisk, .machineSuspended: "macos"
            default: "ubuntu"
            }
        }

        @MainActor private func openWork(
            _ navigation: Navigation, _ app: AppModel, _ actions: ActionModel
        ) async {
            while app.library.macs.first?.isCurrent != true {
                guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return }
            }
            guard let mac = app.library.macs.first else { return }
            let reference = workMachine.map { MachineReference(macID: mac.id, machineID: $0) }
            navigation.machine = reference
            let name = reference.flatMap { app.library.machine($0)?.name } ?? ""
            func request(_ order: MachineOrder) -> ActionModel.Request {
                .init(.machine(reference?.machineID ?? "", order), on: mac.id, name: name)
            }
            func open(_ pages: Route...) async {
                // A column that is still coming in drops the pages over it.
                try? await Task.sleep(for: .seconds(1))
                navigation[pagesOf: .machines] = pages
            }
            func begin(_ kind: MachineAction.Kind) async {
                guard let machine = reference.flatMap({ app.library.machine($0) }), let action = machine.action(kind)
                else { return }
                await actions.begin(action, of: machine, on: mac.id)
            }
            switch self {
            case .creating, .creationStopped, .stopCreating, .removeCreation:
                let order = MacOrder.create(NewMachine(systemID: "ubuntu", name: "build-agent", password: "staged"))
                guard
                    case .creation(let creation) = await actions.perform(
                        .init(order, on: mac.id, name: "build-agent"))
                else { return }
                if self == .stopCreating { actions.delete(creation, on: mac.id) }
                guard self == .removeCreation else { return }
                while true {
                    let stopped = app.library.macs.first?.creations.first { $0.state == .stopped }
                    if let stopped { return actions.delete(stopped, on: mac.id) }
                    guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return }
                }
            case .newMachine: navigation.creating = app.newMachine(beside: nil)
            case .cloneMachine: navigation.cloning = reference.map { CloneSource($0) }
            case .cloneNewTPM: await actions.perform(request(.clone(CloneOrder(name: "Windows 11 copy"))))
            case .cloneSnapshot:
                navigation.cloning = reference.map {
                    CloneSource(
                        $0, snapshot: MachineSnapshot(id: "ubuntu-1", title: "Clean install", createdAt: .now))
                }
            case .renameMachine: navigation.renaming = reference
            case .machineBusy:
                await actions.perform(
                    request(.takeSnapshot(name: nil, includesMemory: true, acceptsStall: false)))
            case .machineStopping: await begin(.shutDown)
            case .machineFailed: await begin(.suspend)
            case .deleteMachine, .deleteRunning: await begin(.delete)
            case .forceStop: await begin(.forceStop)
            case .startFromDisk: await begin(.startFromDisk)
            case .undoSession: await begin(.undoSession)
            case .orderRefused: await actions.perform(request(.start))
            case .orderNotAnswered: actions.show(.unreachable, of: request(.suspend))
            case .confirming: await actions.perform(request(.forceStop))
            case .noPasscode, .allowAgain: await actions.perform(request(.delete(snapshotCount: 0)))
            case .growDisk:
                if let reference { await open(.machineSettings(reference)) }
                navigation.growing = reference
            case .takeSnapshot, .takeSnapshotOff:
                if let reference { await open(.snapshots(reference)) }
                navigation.snapshotting = reference
            case .snapshots, .snapshotsEmpty, .snapshotsStale:
                if let reference { await open(.snapshots(reference)) }
            case .snapshot, .snapshotStale, .revertSnapshot, .deleteSnapshot:
                guard let reference else { return }
                await open(.snapshots(reference), .snapshot(reference, id: "ubuntu-3"))
                await askAboutSnapshot(reference, app, actions)
            case _ where isInGuest:
                if let reference { await openGuest(reference, navigation, app) }
            case .activity, .activityEmpty, .activityStale:
                if let reference { await open(.activity(reference)) }
            case .recordings, .recordingsEmpty, .recordingsOff, .recordingsStale:
                if let reference { await open(.recordings(reference)) }
            case .recording, .recordingPictures, .recordingLost:
                guard let reference else { return }
                let list = RecordingsModel(reference, in: app.library)
                await list.read()
                let wantsVideo = self != .recordingPictures
                guard let recording = list.recordings.first(where: { !$0.videos.isEmpty == wantsVideo }) else {
                    return
                }
                await open(.recordings(reference), .recording(recording, of: reference))
            case .machineSettings, .machineSettingsOff, .machineSettingsStale:
                if let reference { await open(.machineSettings(reference)) }
            default: break
            }
        }

        // MARK: - Inside a machine

        private var isInGuest: Bool { rawValue.hasPrefix("files") || rawValue.hasPrefix("terminal") }

        private func stageGuest(_ mac: DemoMac) {
            let api = mac.mac.api
            switch self {
            case .filesLoading, .terminalConnecting: api.set(transfers: .stall(after: 0))
            case .filesFailed: api.set(transfers: .breakOff(after: 0))
            case .filesSending, .filesGetting: api.set(transfers: .stall(after: 2 << 20))
            case .filesTransferFailed: api.set(transfers: .breakOff(after: 2 << 20))
            case .filesNoAgent, .terminalNoAgent: mac.stopAgent(of: "ubuntu")
            case .filesNotSignedIn: mac.signOut(of: "ubuntu")
            case .terminalFailed: mac.breakShell(of: "ubuntu")
            case .terminalNewKeys:
                api.terminals.changeHostKeys(
                    of: "ubuntu",
                    to: [
                        "SHA256:6GyQpHR2fHKyfnR7uwyWyS5aqk5tAVcNEHrdf6tLBIE",
                        "SHA256:Fv1XO5yp1Cn4UVwcPEuzCmHq5pLAMzUFGYrRjFFYpfI",
                    ])
            default: break
            }
        }

        @MainActor private func openGuest(
            _ machine: MachineReference, _ navigation: Navigation, _ app: AppModel
        ) async {
            // A column that is still coming in drops the pages over it.
            try? await Task.sleep(for: .seconds(1))
            let downloads = MachinePlace(.downloads)
            let transfers = app.library.transfers
            let archive = MachineFile(name: "nightly.tar.gz", kind: .file, sizeBytes: 6 << 20)
            switch self {
            case _ where rawValue.hasPrefix("terminal"):
                navigation[pagesOf: .machines] = [.terminal(machine)]
                guard self == .terminalLost else { return }
                try? await Task.sleep(for: .seconds(3))
                Self.mac?.mac.api.terminals.terminal(of: machine.machineID)?.end(nil)
            case .filesEmpty: navigation[pagesOf: .machines] = [.files(machine, MachinePlace(.desktop))]
            case .filesGone: navigation[pagesOf: .machines] = [.files(machine, downloads.appending("old"))]
            case .filesSending:
                navigation[pagesOf: .machines] = [.files(machine, downloads)]
                let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for name in ["IMG_2041.mov", "invoice.pdf"] {
                    let file = folder.appending(path: name)
                    try? Data(count: 5 << 20).write(to: file)
                    transfers.send(own: file, to: downloads, of: machine)
                }
            case .filesGetting, .filesTransferFailed, .filesArrived:
                navigation[pagesOf: .machines] = [.files(machine, downloads)]
                transfers.get(archive, from: downloads, of: machine)
            default: navigation[pagesOf: .machines] = [.files(machine, downloads)]
            }
        }

        // What the fake Mac got from this screen, for the UI tests.
        @MainActor static var receivedInput: String? {
            guard current == .screenInput, let mac else { return nil }
            return mac.mac.api.screens.screen(of: "ubuntu").map { InputLog($0.inputs).text } ?? ""
        }

        @MainActor private func askAboutSnapshot(
            _ reference: MachineReference, _ app: AppModel, _ actions: ActionModel
        ) async {
            guard self == .revertSnapshot || self == .deleteSnapshot, let machine = app.library.machine(reference)
            else { return }
            let model = SnapshotsModel(reference, in: app.library)
            await model.read()
            guard let list = model.list, let snapshot = model.snapshot("ubuntu-3") else { return }
            if self == .revertSnapshot, let action = machine.action(.revert) {
                await actions.revert(action, of: machine, on: reference.macID, to: snapshot, in: list)
            }
            if self == .deleteSnapshot, let action = machine.action(.deleteSnapshot) {
                await actions.delete(snapshot, action, of: machine, on: reference.macID)
            }
        }

        @MainActor private func openMac(_ navigation: Navigation, _ app: AppModel) async {
            func isReady() -> Bool {
                guard let mac = app.library.macs.first else { return false }
                return mac.machines != nil || isAway
            }
            while !isReady() {
                guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return }
            }
            guard let mac = app.library.macs.first else { return }
            switch self {
            case .macSettings, .macSettingsOffline, .macRemoval, .macRemovedHere, .macNotRemoved:
                navigation.tab = .settings
                navigation[pagesOf: .settings] = [.mac(mac.id)]
            case _ where isScreen: await openScreen(of: mac.id, navigation)
            case .machineGone: navigation.machine = MachineReference(macID: mac.id, machineID: "deleted")
            case .machineSecure: navigation.machine = MachineReference(macID: mac.id, machineID: "windows")
            case .machineOff: navigation.machine = MachineReference(macID: mac.id, machineID: "server")
            default: navigation.machine = MachineReference(macID: mac.id, machineID: "ubuntu")
            }
        }
    }
#endif
