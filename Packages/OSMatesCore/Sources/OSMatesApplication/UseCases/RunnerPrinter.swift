import Foundation
import OSMatesDomain

// The Mac's printer in a Windows guest: the connections the guest agent takes for it, and the printer in Windows
// (ADR-0293).
struct RunnerPrinter {
    static let connectionsAtOnce = 8
    static let sendsAtOnce = 4
    static let connectionWait = Duration.seconds(10)
    static let fullPoll = Duration.milliseconds(100)
    static let retry = Duration.seconds(1)
    static let setUpTries = 3

    var printing: (any GuestPrinting)?
    var accepting: Task<Void, Never>?
    var connections: [UUID: Task<Void, Never>] = [:]
    var reports: Task<Void, Never>?
    // The change of Windows' printers under way, and whether it adds or removes.
    var settingUp: (token: UUID, adds: Bool, task: Task<Void, Never>)?
}

private enum PrinterProblem: Error, CustomStringConvertible {
    case refused(String)

    var description: String {
        switch self {
        case .refused(let words): words
        }
    }
}

extension VirtualMachineRunner {
    // At each hand-out of the agent, and at a change of the setting. Off, a printer Windows has from a snapshot or from
    // before goes too; a machine that never had the setting is left alone.
    func startPrinter() {
        guard makePrinting != nil, installation == nil, let spec = assignment?.spec, spec.guestSystem == .windows,
            let isOn = spec.macPrinter
        else { return }
        if isOn { startPrinting() }
        setUpPrinter(adding: isOn)
    }

    func stopPrinter() async {
        printer.settingUp?.task.cancel()
        printer.settingUp = nil
        printer.accepting?.cancel()
        printer.accepting = nil
        for connection in printer.connections.values { connection.cancel() }
        printer.connections = [:]
        guard let printing = printer.printing else { return }
        printer.printing = nil
        await printing.stop()
        await printer.reports?.value
        printer.reports = nil
    }

    func applyPrinter(_ isOn: Bool) async {
        if !isOn { await stopPrinter() }
        startPrinter()
    }

    // MARK: - The guest's connections

    private func startPrinting() {
        guard printer.accepting == nil, let makePrinting else { return }
        let printing: any GuestPrinting
        if let current = printer.printing {
            printing = current
        } else {
            let (reports, incoming) = AsyncStream.makeStream(of: GuestPrintReport.self)
            printing = makePrinting { report in
                incoming.yield(report)
                if case .stopped = report { incoming.finish() }
            }
            printer.printing = printing
            printer.reports = Task { [weak self] in
                for await report in reports { await self?.record(report) }
            }
        }
        printer.accepting = Task { [weak self] in await self?.takeConnections(for: printing) }
    }

    private func record(_ report: GuestPrintReport) async {
        switch report {
        case .waits(let document): await record(.printJobWaits(document: document))
        case .ended(let document, let outcome):
            await record(.printJobEnded(document: document, ending: outcome.ending, reason: outcome.reason))
        case .stopped: break
        }
    }

    // The agent listens in the guest only while it is asked for the next connection. An ask that failed on the way may
    // have taken one, so the same tunnel is asked for again.
    private func takeConnections(for printing: any GuestPrinting) async {
        let calls = TunnelCalls(
            agent: { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.tunnelAgent()
            }, opens: Turnstile(1), sends: Turnstile(RunnerPrinter.sendsAtOnce), timing: forwardTiming,
            now: elapsedTime(on: forwardTiming.clock))
        var tunnel = GuestTunnelRequest.newID()
        var said: String?
        while !Task.isCancelled {
            guard printer.connections.count < RunnerPrinter.connectionsAtOnce else {
                try? await timing.clock.sleep(for: RunnerPrinter.fullPoll)
                continue
            }
            do {
                let agent = try await tunnelAgent()
                let isTaken = try await agent.nextPrinterConnection(
                    as: tunnel, waiting: RunnerPrinter.connectionWait)
                said = nil
                guard isTaken else { continue }
                let stream = GuestTunnelStream(tunnel, calls: calls)
                tunnel = GuestTunnelRequest.newID()
                guard !Task.isCancelled else { return stream.close(reset: true) }
                serve(stream, by: printing)
            } catch ServiceError.guestFeatureUnavailable(let reason) {
                guard !Task.isCancelled else { return }
                printer.accepting = nil
                printer.settingUp?.task.cancel()
                await record(.printerUnavailable(reason: reason.description))
                return
            } catch {
                guard !Task.isCancelled else { return }
                let words = FailureReason(error).description
                if words != said {
                    log("The guest agent takes no connections for the Mac's printer now: \(words)")
                    said = words
                }
                try? await timing.clock.sleep(for: RunnerPrinter.retry)
            }
        }
    }

    private func serve(_ stream: GuestTunnelStream, by printing: any GuestPrinting) {
        let id = UUID()
        printer.connections[id] = Task { [weak self] in
            await withTaskCancellationHandler {
                await printing.serve(stream)
            } onCancel: {
                stream.close(reset: true)
            }
            await self?.connectionEnded(id)
        }
    }

    private func connectionEnded(_ id: UUID) {
        printer.connections[id] = nil
    }

    // MARK: - The printer in Windows

    // In the background: it may wait for someone to sign in.
    private func setUpPrinter(adding isAdded: Bool) {
        if let current = printer.settingUp {
            guard current.adds != isAdded else { return }
            current.task.cancel()
        }
        let token = UUID()
        printer.settingUp = (
            token, isAdded,
            Task { [weak self] in
                await self?.changePrinter(adding: isAdded)
                await self?.setUpEnded(token)
            }
        )
    }

    private func setUpEnded(_ token: UUID) {
        guard printer.settingUp?.token == token else { return }
        printer.settingUp = nil
    }

    private func changePrinter(adding isAdded: Bool) async {
        var former: (name: String, user: String)?
        for attempt in 1... {
            do {
                if isAdded {
                    try await addPrinter(former: &former)
                } else {
                    try await runOnPrinter(WindowsPrinter.remove)
                }
                return
            } catch {
                guard !Task.isCancelled else { return }
                let reason = FailureReason(error).description
                log("The Mac's printer was not \(isAdded ? "added to" : "removed from") Windows: \(reason)")
                guard attempt < RunnerPrinter.setUpTries else {
                    if isAdded { await record(.printerUnavailable(reason: reason)) }
                    return
                }
                guard (try? await timing.clock.sleep(for: timing.printerRetry)) != nil else { return }
            }
        }
    }

    // Windows makes a printer it adds the default of whoever is signed in, so it is added with someone signed in and
    // their own default goes back.
    private func addPrinter(former: inout (name: String, user: String)?) async throws {
        if try await printerResult(WindowsPrinter.look).exitCode == WindowsPrinter.missing {
            let user = try await signedInUser()
            let name = try await runOnPrinter(WindowsPrinter.defaultPrinter(of: user))
            former = name.isEmpty ? nil : (name, user)
            try await runOnPrinter(WindowsPrinter.add)
            log("Windows has the Mac's printer.")
        }
        if let kept = former {
            try await runOnPrinter(WindowsPrinter.keepDefault(kept.name, of: kept.user))
            former = nil
        }
    }

    private func signedInUser() async throws -> String {
        while true {
            if let user = try await tunnelAgent().sessionState().user { return user }
            try await timing.clock.sleep(for: timing.printerSignInPoll)
        }
    }

    @discardableResult
    private func runOnPrinter(_ command: GuestCommand) async throws -> String {
        let result = try await printerResult(command)
        guard result.exitCode == 0 else {
            let words = String(decoding: result.standardError, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw PrinterProblem.refused(
                result.timedOut
                    ? "Windows did not finish in a minute" : words.isEmpty ? "Windows gave no reason" : words)
        }
        return String(decoding: result.standardOutput, as: UTF8.self)
    }

    private func printerResult(_ command: GuestCommand) async throws -> GuestCommandResult {
        let agent = try await tunnelAgent()
        let started = try await agent.startProcess(command.process, id: GuestProcessID.makeProcess(), again: false)
        let channel = AgentProcessChannel(agent: agent, process: started.process)
        let result = try await channel.complete(input: nil, outputLimit: GuestText.maximumLength)
        await channel.releaseWhenAnswered()
        return result
    }
}
