import Foundation

// Why a machine is off, failed or stays suspended, where no error says it.
public indirect enum MachineEnd: Codable, Hashable, Sendable, Worded {
    case turnedOff
    case stoppedBeforeStart
    case shutDownBeforeStart
    case workerTerminated
    case turnedOffPaused(PauseReason)
    case guestDidNotShutDown(within: Duration)
    // Still starting, restoring or taking a snapshot.
    case stillBusy(after: Duration)
    // The kernel's words are the guest's, which the event and the console log keep (ADR-0102).
    case kernelPanicked
    case windowsStalled(Duration)
    case windowsStillShuttingDown(Duration)
    case windowsRestarts(Int, within: Duration, WindowsRestartScreen)
    // An imported Windows that lacks the preparation for this Mac's disk (ADR-0117).
    case windowsNotPrepared(FailureReason)
    case volumeDetached(String)
    case volumeUnreadable(String)
    case heldByAnotherWorker(machine: String, process: Int32?, build: String?, installing: Bool)
    case suspendedNoColdStart(String)
    // The engine's reason.
    case memoryNotRestored(String)
    case updateMemoryNotRestored(savedBy: String, runningOn: String, FailureReason)
    // Each with why the memory did not load.
    case staysSuspended(FailureReason)
    case memoryNotDiscarded(FailureReason, FailureReason)
    case notStartedFromDisk(FailureReason, FailureReason)
    case macOSInstalled
    // No osmatesd of this worker's build took its installation back (ADR-0093).
    case installationNotTaken(byBuild: String)
    case installationNotTakenBack(within: Duration)
    // It said its installation was done.
    case guestStayedOn(after: Duration)
    case workerForceQuit
    case workerExitedBeforeCheckIn
    case workerExited
    case startCancelled
    case usbStayed(device: String, USBRefusal, FailureReason)

    public func description(in words: Wording) -> String {
        switch self {
        case .turnedOff: words("osmatesd turned the machine off.")
        case .stoppedBeforeStart: words("osmatesd stopped the machine before it started.")
        case .shutDownBeforeStart: words("The machine was shut down before it started.")
        case .workerTerminated:
            words("The machine was turned off as by a power cut: its worker was terminated.")
        case .turnedOffPaused(let reason):
            words("The machine was paused, so it was turned off as by a power cut: \(reason.cause(in: words)).")
        case .guestDidNotShutDown(let limit):
            words(
                """
                The guest did not shut down within \(words.duration(limit)), so the machine was turned off as by a \
                power cut.
                """)
        case .stillBusy(let limit):
            words(
                """
                The machine was still starting, restoring or taking a snapshot after \(words.duration(limit)), so it \
                was turned off as by a power cut.
                """)
        case .kernelPanicked:
            words(
                """
                The guest's kernel panicked; its event and the console log hold the kernel's message. OSMates turned \
                the machine off.
                """)
        case .windowsStalled(let stall):
            words(
                """
                Windows showed no progress for \(words.duration(stall)) while it shut down, so the machine was turned \
                off as by a power cut.
                """)
        case .windowsStillShuttingDown(let limit):
            words(
                """
                Windows was still shutting down after \(words.duration(limit)), so the machine was turned off as by a \
                power cut.
                """)
        case .windowsRestarts(let count, let limit, let screen):
            Self.windowsRestarts(count, within: words.duration(limit), screen, in: words)
        case .windowsNotPrepared(let restarts):
            words(
                """
                \(words.reason(restarts)) Windows did not find its disk driver: start the old machine in its app, run \
                Prepare for OSMates from the OSMATES disc and import it again.
                """)
        case .volumeDetached(let volume): words("\(volume) isn't attached")
        case .volumeUnreadable(let volume): words("\(volume) can't be read")
        case .heldByAnotherWorker(let machine, let process, let build, let installing):
            Self.held(machine, process: process, build: build, installing: installing, in: words)
        case .suspendedNoColdStart(let machine):
            words(
                """
                \(machine) is suspended, so it does not boot over its saved memory. A start resumes it, a spec file's \
                with savedState suspension in the spec; a stop that discards the memory turns it off.
                """)
        case .memoryNotRestored(let reason): words("The saved memory did not load: \(reason)")
        case .updateMemoryNotRestored(let saved, let running, let reason):
            words(
                """
                Its memory, saved by OSMates \(saved) for the update, does not load in OSMates \(running): \
                \(words.clause(reason)).
                """)
        case .staysSuspended(let memory): words("\(words.clause(memory)). It stays suspended.")
        case .memoryNotDiscarded(let memory, let reason):
            words("\(words.clause(memory)). Its memory cannot be discarded: \(words.reason(reason))")
        case .notStartedFromDisk(let memory, let reason):
            words("\(words.clause(memory)). Starting it from its disk failed too: \(words.reason(reason))")
        case .macOSInstalled: words("macOS is installed.")
        case .installationNotTaken(let build):
            words("osmatesd runs OSMates \(build), which does not take an installation of another build back.")
        case .installationNotTakenBack(let limit):
            words("No osmatesd took the installation back within \(words.duration(limit)).")
        case .guestStayedOn(let grace):
            words(
                """
                The guest did not turn itself off within \(words.duration(grace)) of saying it was installed, so \
                osmatesd turns it off.
                """)
        case .workerForceQuit: words("Powered off; the worker did not answer and was force-quit.")
        case .workerExitedBeforeCheckIn: words("The worker exited before it checked in.")
        case .workerExited: words("The worker exited without reporting a final state.")
        case .startCancelled: words("Its start, which waited for a machine to stop, was cancelled.")
        case .usbStayed(let device, let refusal, let reason):
            words(
                """
                \(device) stayed in the machine, as its detach failed (\(words.clause(reason))): \
                \(refusal.reason(in: words).clause). OSMates turned the machine off.
                """)
        }
    }

    private static func windowsRestarts(
        _ count: Int, within limit: String, _ screen: WindowsRestartScreen, in words: Wording
    ) -> String {
        switch screen {
        case .stopCode(let code?):
            words(
                """
                Windows restarted \(count) times in a row, each within \(limit) of starting, so OSMates turned it off. \
                Its screen showed stop code \(code); vm events names it.
                """)
        case .stopCode(nil):
            words(
                """
                Windows restarted \(count) times in a row, each within \(limit) of starting, so OSMates turned it off. \
                Its screen showed a stop code; vm events names it.
                """)
        case .notReadYet:
            words(
                """
                Windows restarted \(count) times in a row, each within \(limit) of starting, so OSMates turned it off. \
                Its screen was not read yet; vm events shows its stop code once it is.
                """)
        case .notReadInTime:
            words(
                """
                Windows restarted \(count) times in a row, each within \(limit) of starting, so OSMates turned it off. \
                Its screen was not read in time.
                """)
        }
    }

    private static func held(
        _ machine: String, process: Int32?, build: String?, installing: Bool, in words: Wording
    ) -> String {
        switch (process.map { String($0) }, build, installing) {
        case (let process?, let build?, false):
            words("Another worker (process \(process), OSMates \(build)) holds \(machine)'s bundle.")
        case (let process?, let build?, true):
            words("Another worker (process \(process), OSMates \(build)) holds \(machine)'s staged files.")
        case (let process?, nil, false): words("Another worker (process \(process)) holds \(machine)'s bundle.")
        case (let process?, nil, true): words("Another worker (process \(process)) holds \(machine)'s staged files.")
        case (nil, _, false): words("Another worker holds \(machine)'s bundle.")
        case (nil, _, true): words("Another worker holds \(machine)'s staged files.")
        }
    }
}

// What OSMates read on a Windows guest's screen while it restarted again and again.
public enum WindowsRestartScreen: Codable, Hashable, Sendable {
    // The number alone: its name is read off the guest's screen.
    case stopCode(String?)
    case notReadYet
    case notReadInTime
}
