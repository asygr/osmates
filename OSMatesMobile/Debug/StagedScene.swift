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
            case .stale, .machineStale, .screenMacAway: .dropped(.unreachable)
            case .connecting, .machineConnecting, .screenConnecting, .screenReconnecting: .dropped(nil)
            case .unreachable, .vpnNeeded, .macSettingsOffline, .machineUnreachable, .macRemovedHere:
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
            case .empty, .demo, .settingsDemo, .unreadable: false
            default: camera == nil && pairing == nil && self != .addMac && self != .address
            }
        }

        @MainActor private static var mac: DemoMac?

        @MainActor func model(device: DeviceDescription, agent: UserAgent) -> AppModel {
            var macs: [PairedMac] = []
            var connectors: [String: StagedConnector] = [:]
            let names = self == .severalMacs ? ["Mac Studio", "MacBook Pro"] : ["Mac Studio"]
            for name in hasMacs ? names : [] {
                guard let mac = try? DemoMac(name: name, agent: agent) else { continue }
                Self.mac = mac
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
                    mac: mac, connection: name == names[0] ? connection : .failed(.unreachable),
                    lasts: .seconds(isScreen && self != .screenConnecting ? 4 : 1))
            }
            let store: any MacStore =
                switch self {
                case .unreadable: UnreadableStore()
                case .macNotRemoved: FullStore(macs: macs)
                default: DemoStore(macs)
                }
            return AppModel(
                library: MacLibrary(store: store, connector: StagedConnectors(byMac: connectors), paths: NoPaths()),
                service: StagedPairing(outcome: pairing ?? .waiting), device: device,
                makeDemo: { try Composition.demo(agent: agent) })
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
            private let lasts: Duration
            private let count = Mutex(0)

            init(mac: DemoMac, connection: Connection, lasts: Duration) {
                self.mac = mac
                self.connection = connection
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
                    Task { [mac, lasts] in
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
                        id: "studio", name: "Mac Studio", pin: KeyPin(sha256: Data()), signingKey: Data(),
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

        @MainActor func open(_ navigation: Navigation, _ app: AppModel) {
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
            case .screenGone: api.removeMachine(id)
            default: break
            }
        }

        // What the fake Mac got from this screen, for the UI tests.
        @MainActor static var receivedInput: String? {
            guard current == .screenInput, let mac else { return nil }
            return mac.mac.api.screens.screen(of: "ubuntu").map { InputLog($0.inputs).text } ?? ""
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
