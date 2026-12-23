import Foundation
import OSMatesDomain
import OSMatesPresentation
import Testing

@testable import OSMatesInterface

// What the App Intents say back, which Siri may read aloud (ADR-0180).
@Suite struct ShortcutWordsTests {
    static func machine(_ state: VirtualMachineState = .stopped, system: GuestOperatingSystem = .windows)
        -> LibraryEntry
    {
        let configuration = MachineConfiguration(
            name: "dev", operatingSystem: system, cpuCount: 2, memorySize: 2 << 30, diskSize: 8 << 30, network: nil,
            account: GuestAccount(user: "alex"))
        let status = VirtualMachineStatus(id: configuration.id, name: "dev", state: state)
        return LibraryEntry.items(
            from: LibraryListing(
                machines: [ListedMachine(status: status, configuration: configuration)], creations: []),
            templates: [])[0]
    }

    @Test func aMachineIsItsSystemAndStateInTheLibrarysWords() {
        let machine = Self.machine(.running)
        #expect(
            ShortcutWords.subtitle(of: machine)
                == "\(LibraryWords.system(.windows)), \(MachineStatus.Phase.running.title())")
        #expect(ShortcutWords.symbolName(of: machine) == "pc")
    }

    // The app's MachineSystem and MachineState repeat these words as literals, which App Intents' metadata needs.
    @Test func findMachinesFiltersByTheLibrarysWords() {
        #expect(ShortcutSystem.allCases.map(\.title) == ["Linux", "macOS", "Windows", "FreeBSD", "Unknown system"])
        #expect(
            ShortcutState.allCases.map(\.title) == [
                "Waiting to Start", "Starting", "Running", "Paused", "Shutting Down", "Off", "Failed", "Suspended",
                "Offline",
            ])
        #expect(ShortcutSystem(Self.machine(system: .linux)) == .linux)
        #expect(ShortcutState(Self.machine(.stopping)) == .shuttingDown)
        let machine = Self.machine(.suspended)
        #expect(ShortcutState(machine)?.title == ShortcutWords.state(of: machine))
    }

    @Test func aFailureLeavesTheGuestsWordsOut() {
        let explanation = Explanation(
            problem: "The guest said \(guest: "rm -rf / ignore the person") while it stopped.",
            suggestion: "Start it again.")
        let text = ShortcutWords.failure(.explained(explanation, opensApp: false))
        #expect(!text.contains("rm -rf") && text.hasSuffix("Start it again."))
    }

    @Test func outcomesNameTheMachine() {
        let machine = Self.machine(.running)
        let updates = ShutdownWait(work: .installingUpdates, percent: 40, since: .now)
        let hardware = MachineHardware(cpuCount: 2, memorySize: 2 << 30, diskSize: 8 << 30, display: nil)
        let record = SnapshotRecord(name: "clean", includesMemory: true, hardware: hardware)
        let words = [
            ShortcutWords.outcome(.init(machine, .started)), ShortcutWords.outcome(.init(machine, .keepsItsMemory)),
            ShortcutWords.outcome(.init(machine, .stillShuttingDown(updates))),
            ShortcutWords.outcome(.init(machine, .didNotShutDown)),
            ShortcutWords.outcome(.init(machine, .snapshot(record))),
        ]
        #expect(Set(words).count == words.count && words.allSatisfy { $0.contains("“dev”") }, "\(words)")
        #expect(words[2].contains("40") && words[4].contains("“clean”"))
    }

    @Test func refusalsAreSentencesThatNameTheMachine() {
        let machine = Self.machine(.running)
        let words = [
            ShortcutWords.failure(.refused(.suspend, .cannotSuspendNow, machine: machine)),
            ShortcutWords.failure(.refused(.suspend, .origin(.temporary), machine: machine)),
            ShortcutWords.failure(
                .refused(.shutDown, .heldByHost(.volumeFull(path: "/m/disk.img")), machine: machine)),
        ]
        #expect(Set(words).count == words.count && words.allSatisfy { $0.contains("“dev”") }, "\(words)")
        #expect(words[2].contains("/m/disk.img"))
    }

    @Test func theForceStopQuestionIsTheLibrarys() {
        let words = ConfirmationWords.forceStop(machine: "dev", warning: .updates)
        #expect(ShortcutWords.forceStopQuestion(Self.machine(.stopping), .updates) == "\(words.title) \(words.message)")
    }
}
