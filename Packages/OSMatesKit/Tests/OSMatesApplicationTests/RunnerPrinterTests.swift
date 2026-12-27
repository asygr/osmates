import Foundation
import OSMatesExpectations
import OSMatesTesting
import Testing

@testable import OSMatesApplication
@testable import OSMatesDomain

// The Mac's printer in a Windows guest: the agent's connections reach the printer, and Windows gets and loses it with
// the setting (ADR-0293).
@Suite(.timeLimit(.minutes(1))) struct RunnerPrinterTests {
    let engine = FakeEngine()
    let printers = Locked<[FakeGuestPrinting]>([])
    // What Windows has: whether the printer is there, and the exit code of its next `add`s.
    let windows = Locked(Windows())

    struct Windows {
        var hasPrinter = false
        var failures = 0
        var ran: [String] = []
        var kept: [String] = []
    }

    static func step(_ command: GuestCommand) -> String {
        let script = decoded(command)
        if script.contains("Add-Printer") { return "add" }
        if script.contains("Remove-Printer") { return "remove" }
        if script.contains("SetDefaultPrinter") { return "keep" }
        if script.contains("Where-Object Default") { return "default" }
        return script.contains("exit 3") ? "look" : "?"
    }

    static func decoded(_ command: GuestCommand) -> String {
        guard let encoded = command.arguments.last, let data = Data(base64Encoded: encoded) else { return "" }
        return String(data: data, encoding: .utf16LittleEndian) ?? ""
    }

    var responder: FakeGuestAgent.Responder {
        { [windows] command in
            let step = Self.step(command)
            return windows.withLock { windows in
                if step != "?" { windows.ran.append(step) }
                switch step {
                case "look": return GuestCommandResult(exitCode: windows.hasPrinter ? 0 : 3)
                case "add":
                    guard windows.failures == 0 else {
                        windows.failures -= 1
                        return GuestCommandResult(exitCode: 1, standardError: Data("The spooler is off.\r\n".utf8))
                    }
                    windows.hasPrinter = true
                case "remove": windows.hasPrinter = false
                case "default": return GuestCommandResult(exitCode: 0, standardOutput: Data("Büro".utf8))
                case "keep":
                    windows.kept.append("\(command.environment[WindowsPrinter.kept] ?? "-") as \(command.user ?? "-")")
                default: break
                }
                return GuestCommandResult(exitCode: 0)
            }
        }
    }

    func running(
        _ setting: Bool?, system: GuestOperatingSystem = .windows, signedIn: Bool = true
    ) async throws -> (VirtualMachineRunner, FakeMachine, Task<Void, Never>, FakeWorkerCoordinator) {
        var spec = RunnerWindowsGraphicsDriverTests.spec()
        spec.acceleratedGraphics = nil
        spec.guestSystem = system
        spec.macPrinter = setting
        let responder = responder
        engine.prepareGuest = { guest in
            guest.identity = FakeGuestAgent.identity(system: system)
            guest.responder = responder
            guest.session = GuestSessionState(
                isGraphical: true, user: signedIn ? "dat" : nil, showsLoginScreen: !signedIn)
        }
        let assignment = MachineAssignment(spec: spec)
        let coordinator = FakeWorkerCoordinator(assignment: assignment)
        let printers = printers
        let runner = VirtualMachineRunner(
            id: spec.id, worker: 77, coordinator: coordinator, engine: engine, hostNetwork: FakeHostNetwork(),
            retryDelays: [.milliseconds(1)],
            timing: VirtualMachineRunner.Timing(
                heartbeatInterval: .milliseconds(20), heartbeatTimeout: .milliseconds(200),
                printerSignInPoll: .milliseconds(20), printerRetry: .milliseconds(10)),
            guestAgents: .success(FakeGuestAgent.packages), forwardTiming: PortForwardingTests.quick,
            printing: { report in
                let printer = FakeGuestPrinting(report: report)
                printers.withLock { $0.append(printer) }
                return printer
            })
        let run = Task { await runner.run(assignment) }
        try await eventually { coordinator.reportedStates == [.running] }
        _ = try await runner.waitForAgent(upTo: .seconds(10))
        return (runner, try #require(engine.machines.last), run, coordinator)
    }

    func stop(_ machine: FakeMachine, _ run: Task<Void, Never>) async throws {
        machine.finish(with: .stopped)
        try await value(of: run)
    }

    // Windows makes a printer it adds the default, so the person's own goes back, by a name no script holds.
    @Test func addsThePrinterOnceAndKeepsTheDefault() async throws {
        let (_, machine, run, _) = try await running(true)
        try await eventually { windows.value.ran == ["look", "default", "add", "keep"] }
        #expect(windows.value.kept == ["Büro as dat"])
        #expect(windows.value.hasPrinter)
        try await stop(machine, run)
    }

    @Test func leavesAPrinterWindowsHas() async throws {
        windows.withLock { $0.hasPrinter = true }
        let (_, machine, run, _) = try await running(true)
        try await eventually { windows.value.ran == ["look"] }
        try await stop(machine, run)
        #expect(windows.value.ran == ["look"])
    }

    @Test func waitsForSomeoneSignedIn() async throws {
        let (_, machine, run, _) = try await running(true, signedIn: false)
        try await eventually { windows.value.ran == ["look"] }
        try await Task.sleep(for: .milliseconds(60))
        #expect(windows.value.ran == ["look"])
        machine.guest.session = GuestSessionState(isGraphical: true, user: "dat")
        try await eventually { windows.value.ran == ["look", "default", "add", "keep"] }
        try await stop(machine, run)
    }

    @Test func triesAgainThenSaysWhatWindowsSaid() async throws {
        windows.withLock { $0.failures = 3 }
        let (_, machine, run, coordinator) = try await running(true)
        try await eventually {
            coordinator.events.contains(.printerUnavailable(reason: "The spooler is off."))
        }
        #expect(windows.value.ran.filter { $0 == "add" }.count == 3)
        try await stop(machine, run)
    }

    // The guest's connections reach the printer, and its answers go back.
    @Test func connectionsReachThePrinter() async throws {
        let (_, machine, run, coordinator) = try await running(true)
        machine.guest.tunnels.print(Data("one".utf8))
        machine.guest.tunnels.print(Data("two".utf8))
        try await eventually { machine.guest.tunnels.printed.count == 6 }
        let printer = try #require(printers.value.first)
        #expect(printers.value.count == 1)
        #expect(Set(printer.requests) == ["one", "two"])
        printer.report(.waits("Invoice"))
        printer.report(.ended("Invoice", .failed("no paper")))
        let ended = VirtualMachineEvent.Kind.printJobEnded(document: "Invoice", ending: .failed, reason: "no paper")
        try await eventually { coordinator.events.contains(ended) }
        #expect(coordinator.events.filter { $0 == .printJobWaits(document: "Invoice") || $0 == ended }.last == ended)
        try await stop(machine, run)
        #expect(printer.isStopped)
    }

    @Test func theSettingChangesARunningMachine() async throws {
        let (runner, machine, run, _) = try await running(nil)
        #expect(printers.value.isEmpty)
        #expect(windows.value.ran.isEmpty)
        try await runner.apply(.macPrinter(true))
        try await eventually { windows.value.ran == ["look", "default", "add", "keep"] }
        try await runner.apply(.macPrinter(false))
        #expect(printers.value.map(\.isStopped) == [true])
        try await eventually { !windows.value.hasPrinter }
        try await stop(machine, run)
    }

    // A clone an agent made, and a machine whose disk came back from a snapshot, still have it.
    @Test func offTakesOutWhatTheDiskHas() async throws {
        windows.withLock { $0.hasPrinter = true }
        let (_, machine, run, _) = try await running(false)
        try await eventually { !windows.value.hasPrinter }
        #expect(printers.value.isEmpty)
        try await stop(machine, run)
    }

    @Test func aLinuxMachineGetsNone() async throws {
        let (_, machine, run, _) = try await running(true, system: .linux)
        try await Task.sleep(for: .milliseconds(60))
        #expect(printers.value.isEmpty)
        #expect(windows.value.ran.isEmpty)
        try await stop(machine, run)
    }
}

// Answers each connection with what it asked.
final class FakeGuestPrinting: GuestPrinting {
    let report: @Sendable (GuestPrintReport) -> Void
    private let served = Locked<[String]>([])
    private let stopped = Locked(false)

    init(report: @escaping @Sendable (GuestPrintReport) -> Void) {
        self.report = report
    }

    var requests: [String] { served.value }
    var isStopped: Bool { stopped.value }

    func serve(_ connection: any HostStream) async {
        guard let asked = try? await connection.read(upTo: 1024) else { return }
        served.withLock { $0.append(String(decoding: asked, as: UTF8.self)) }
        try? await connection.write(asked)
        await connection.finishWriting()
        connection.close(reset: false)
    }

    func stop() async {
        stopped.withLock { $0 = true }
        report(.stopped)
    }
}
