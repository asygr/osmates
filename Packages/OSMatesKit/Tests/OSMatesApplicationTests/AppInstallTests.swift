import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Synchronization
import Testing

@Suite(.timeLimit(.minutes(1))) struct AppInstallTests {
    // Android's package manager, as it answers its shell.
    final class PackageManager: Sendable {
        let commands = Mutex<[[String]]>([])
        let written = Mutex<[Data]>([])
        let refusal: String?
        let starts: Bool

        init(refusal: String? = nil, starts: Bool = true) {
            self.refusal = refusal
            self.starts = starts
        }

        func answer(_ command: GuestCommand) -> GuestCommandResult {
            if command.arguments.last?.contains("sys.boot_completed") == true {
                return GuestCommandResult(exitCode: starts ? 0 : nil, timedOut: !starts)
            }
            guard command.arguments.starts(with: ["cmd", "package"]) else { return GuestCommandResult(exitCode: 127) }
            let arguments = Array(command.arguments.dropFirst(2))
            commands.withLock { $0.append(arguments) }
            switch arguments.first {
            case "install-create":
                return GuestCommandResult(
                    exitCode: 0, standardOutput: Data("Success: created install session [42]\n".utf8))
            case "install-write":
                written.withLock { $0.append(command.standardInput ?? Data()) }
                return GuestCommandResult(exitCode: 0, standardOutput: Data("Success: streamed bytes\n".utf8))
            case "install-commit":
                guard let refusal else {
                    return GuestCommandResult(exitCode: 0, standardOutput: Data("Success\n".utf8))
                }
                return GuestCommandResult(exitCode: 1, standardOutput: Data("Failure [\(refusal)]\n".utf8))
            default:
                return GuestCommandResult(exitCode: 0, standardOutput: Data("Success\n".utf8))
            }
        }
    }

    let store = FakeMachineStore()
    let host = FakeHostFileSystem()

    func runningPhone(
        with manager: PackageManager, on system: GuestOperatingSystem = .android
    ) async throws -> VirtualMachineSupervisor {
        let control = FakeMachineControl(guest: FakeGuestAgent { manager.answer($0) })
        let supervisor = VirtualMachineSupervisor(
            networks: FakeNetworkProvider(), launcher: FakeWorkerLauncher(), library: .fake(store: store),
            hostNetwork: FakeHostNetwork(), processes: FakeProcessMonitor(), processIdentifier: 1, version: "1")
        var machine = try await supervisor.createMachine(
            MachineRequest(name: "phone", image: "debian-13", cpuCount: 2, memorySize: 2 << 30, diskSize: 8 << 30))
        machine.operatingSystem = system
        machine.display = DisplaySpec(width: 720, height: 1280)
        machine.processor = .standard
        machine.clipboard = .off
        try await store.update(machine)
        _ = try await supervisor.startMachine(named: "phone")
        _ = try await supervisor.checkIn(machine.id, worker: 7, control: control)
        try await supervisor.report(.running, detail: nil, for: machine.id)
        return supervisor
    }

    func install(
        _ files: [String], with manager: PackageManager, on system: GuestOperatingSystem = .android
    ) async throws -> JobStatus {
        let jobs = JobQueue(
            service: try await runningPhone(with: manager, on: system), output: FakeJobOutputStore(), host: host,
            startTimeout: .seconds(5), offersAndroid: true)
        let job = try await jobs.startJob(.installApp(machine: "phone", files: files), media: nil)
        return try await jobs.job(job.id, waiting: .seconds(30))
    }

    @Test func sendsEveryFileInOneSession() async throws {
        host[file: "/Users/me/base.apk"] = Data("base".utf8)
        host[file: "/Users/me/ứng dụng.apk"] = Data("split!".utf8)
        let manager = PackageManager()
        let job = try await install(["/Users/me/base.apk", "/Users/me/ứng dụng.apk"], with: manager)
        #expect(job.state == .succeeded && job.result == .installedApp(AppInstallResult(files: 2, bytes: 10)))
        #expect(job.summary == "Install base.apk, ứng dụng.apk in phone")
        #expect(
            manager.commands.withLock(\.self) == [
                ["install-create", "-S", "10"], ["install-write", "-S", "4", "42", "0.apk", "-"],
                ["install-write", "-S", "6", "42", "1.apk", "-"], ["install-commit", "42"],
            ])
        #expect(manager.written.withLock(\.self) == [Data("base".utf8), Data("split!".utf8)])
    }

    @Test func givesAndroidsReasonAndClosesTheSession() async throws {
        host[file: "/Users/me/base.apk"] = Data("base".utf8)
        let manager = PackageManager(refusal: "INSTALL_FAILED_NO_MATCHING_ABIS")
        let job = try await install(["/Users/me/base.apk"], with: manager)
        #expect(job.state == .failed)
        #expect(job.failure?.description.contains("INSTALL_FAILED_NO_MATCHING_ABIS") == true)
        #expect(manager.commands.withLock(\.last) == ["install-abandon", "42"])
    }

    @Test func installsNothingBeforeAndroidHasStarted() async throws {
        host[file: "/Users/me/base.apk"] = Data("base".utf8)
        let manager = PackageManager(starts: false)
        let job = try await install(["/Users/me/base.apk"], with: manager)
        #expect(job.failure?.description.contains("hasn't finished starting") == true)
        let commands = manager.commands.withLock(\.self)
        #expect(commands.isEmpty)
    }

    @Test(arguments: ["/Users/me/missing.apk", "/Users/me/notes.txt"])
    func refusesWhatIsNoAPK(file: String) async throws {
        host[file: "/Users/me/notes.txt"] = Data("notes".utf8)
        let manager = PackageManager()
        let job = try await install([file], with: manager)
        let commands = manager.commands.withLock(\.self)
        #expect(job.state == .failed && commands.isEmpty)
    }

    @Test func refusesAMachineWithoutAndroid() async throws {
        host[file: "/Users/me/base.apk"] = Data("base".utf8)
        let manager = PackageManager()
        let job = try await install(["/Users/me/base.apk"], with: manager, on: .linux)
        #expect(job.failure?.description.contains("does not run Android") == true)
        let commands = manager.commands.withLock(\.self)
        #expect(commands.isEmpty)
    }

    @Test func onlyAndroidsKeyboardHasItsButtons() async throws {
        let back = InputAction.press(Keystroke(.androidBack))
        let phone = try await runningPhone(with: PackageManager())
        let id = try #require(try await phone.virtualMachines().first?.id)
        try await phone.perform([back], on: id, frame: nil)

        let linux = try await AppInstallTests().runningPhone(with: PackageManager(), on: .linux)
        let other = try #require(try await linux.virtualMachines().first?.id)
        await #expect(throws: ServiceError.invalidInput(FailureReason(InputError.unsupportedKey(.androidBack)))) {
            try await linux.perform([back], on: other, frame: nil)
        }
    }

    @Test func signInAndAppsAloneArentForAndroid() async throws {
        let supervisor = try await runningPhone(with: PackageManager())
        let error = await #expect(throws: ServiceError.self) {
            _ = try await supervisor.signIn("phone", assumingLocked: false)
        }
        #expect(error?.description.contains("Android") == true)
        await #expect(throws: ServiceError.guestFeatureUnavailable(.appLaunchers(.notOnThisMachine))) {
            _ = try await supervisor.setSeamless(machine: "phone", on: true)
        }
    }
}
