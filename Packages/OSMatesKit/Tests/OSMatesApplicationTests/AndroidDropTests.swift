import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesApplication

// Files dropped on an Android machine's window: APK files install as one app, the others go to Downloads.
extension VirtualMachineRunnerTests {
    func phone(
        _ files: FakeHostFileSystem, _ manager: AppInstallTests.PackageManager
    ) async throws -> (VirtualMachineRunner, FakeMachine, Task<Void, Never>, sent: @Sendable () -> [GuestCommand]) {
        let (runner, machine, run, _) = try await shareMachine(files: files, system: .android)
        let commands = Locked<[GuestCommand]>([])
        machine.guest.responder = { command in
            guard command.arguments.first == "sh", command.arguments.count > 3 else { return manager.answer(command) }
            commands.withLock { $0.append(command) }
            return GuestCommandResult(exitCode: 0)
        }
        try await eventually { await runner.agentStatus().guest != nil }
        return (runner, machine, run, { commands.withLock(\.self) })
    }

    @Test(.timeLimit(.minutes(1))) func installsTheAppAndCopiesTheRest() async throws {
        let files = FakeHostFileSystem()
        files[file: "/Users/me/base.apk"] = Data("base".utf8)
        files[file: "/Users/me/split.APK"] = Data("split".utf8)
        files[file: "/Users/me/photo.jpg"] = Data("photo".utf8)
        files.addFolder("/Users/me/album.apk")
        let manager = AppInstallTests.PackageManager()
        let (runner, machine, run, sent) = try await phone(files, manager)
        let steps = Locked<[AndroidDrop.Step]>([])
        let result = try await runner.dropInAndroid([
            "/Users/me/photo.jpg", "/Users/me/base.apk", "/Users/me/album.apk/", "/Users/me/split.APK",
        ]) { step in steps.withLock { $0.append(step) } }

        #expect(result.copied == 2 && result.installed == 2 && result.refusal == nil)
        #expect(manager.written.withLock(\.self) == [Data("base".utf8), Data("split".utf8)], "one session")
        let copy = try #require(sent().first)
        #expect(sent().count == 1 && copy.arguments.count == 5)
        #expect(copy.arguments[4].hasPrefix(".osmates-"))
        let input = String(decoding: copy.standardInput ?? Data(), as: UTF8.self)
        #expect(input == "tar of /Users/me/photo.jpg, /Users/me/album.apk under \(copy.arguments[4])")
        #expect(steps.withLock { $0.last } == .installing(1) || steps.withLock { $0.last } == .installing(nil))
        machine.finish(with: .stopped)
        await run.value
    }

    // Android's shared storage holds no links.
    @Test(.timeLimit(.minutes(1))) func leavesLinksOutOfADropOnAndroid() async throws {
        let files = FakeHostFileSystem()
        files.addFolder("/Users/me/site", size: 20, count: 4, links: SymbolicLinks(["site/current"]))
        files.addChosenLink("/Users/me/latest.apk")
        let (runner, machine, run, sent) = try await phone(files, AppInstallTests.PackageManager())
        let result = try await runner.dropInAndroid(["/Users/me/site/", "/Users/me/latest.apk"]) { _ in }

        #expect(result.copied == 1 && result.installed == 0)
        #expect(result.leftOutLinks == SymbolicLinks(["site/current", "latest.apk"]))
        #expect(files.keepsLinks == [false])
        await #expect(throws: ServiceError.clipboardLeftOut(.clipboard(.onlyLinks))) {
            _ = try await runner.dropInAndroid(["/Users/me/latest.apk"]) { _ in }
        }
        #expect(sent().count == 1)
        machine.finish(with: .stopped)
        await run.value
    }

    @Test(.timeLimit(.minutes(1))) func keepsTheCopiedFilesWhenAndroidRefusesTheApp() async throws {
        let files = FakeHostFileSystem()
        files[file: "/Users/me/base.apk"] = Data("base".utf8)
        files[file: "/Users/me/photo.jpg"] = Data("photo".utf8)
        let manager = AppInstallTests.PackageManager(refusal: "INSTALL_FAILED_NO_MATCHING_ABIS")
        let (runner, machine, run, _) = try await phone(files, manager)
        let result = try await runner.dropInAndroid(["/Users/me/base.apk", "/Users/me/photo.jpg"]) { _ in }
        #expect(result.copied == 1 && result.installed == 0)
        #expect(result.refusal.map { "\($0)".contains("INSTALL_FAILED_NO_MATCHING_ABIS") } == true)
        machine.finish(with: .stopped)
        await run.value
    }

    @Test(.timeLimit(.minutes(1))) func theSwitchRefusesADropOnAndroid() async throws {
        let files = FakeHostFileSystem()
        files[file: "/Users/me/photo.jpg"] = Data("photo".utf8)
        let (runner, machine, run, sent) = try await phone(files, AppInstallTests.PackageManager())
        try await runner.apply(.dragAndDrop(false))
        await #expect(throws: ServiceError.self) {
            _ = try await runner.dropInAndroid(["/Users/me/photo.jpg"]) { _ in }
        }
        #expect(sent().isEmpty)
        machine.finish(with: .stopped)
        await run.value
    }

    @Test(.timeLimit(.minutes(1))) func appliesThePlaceThroughTheMachine() async throws {
        let (runner, machine, run, _) = try await phone(FakeHostFileSystem(), AppInstallTests.PackageManager())
        let place = MachineLocation.place(latitude: 21.0285, longitude: 105.8542)
        try await runner.apply(.location(place))
        try await runner.apply(.location(nil))
        #expect(machine.locations == [place, nil])
        machine.finish(with: .stopped)
        await run.value
    }
}
