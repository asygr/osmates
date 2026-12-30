import Foundation
import OSMatesFakeMac
import OSMatesMobileApplication
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesMobileKeys
import OSMatesMobileTesting
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import Testing

@testable import OSMatesMobileClient

// Orders of the real client to the fake Mac.
@Suite(.timeLimit(.minutes(1))) struct ManageTests {
    let secret = Data(repeating: 7, count: 32)

    func pair(_ server: TLSMac, _ keys: MemoryKeys) async throws -> PairedMac {
        server.desk.open(.scan(secret: secret))
        let link = PairingLink(
            name: "Mac Studio", tlsKeyHash: server.pin.sha256, secret: secret, addresses: [server.address.text])
        let client = PairingClient(keys: keys, agent: agent)
        let code = try client.code(in: try #require(link.url).absoluteString)
        let conversation = try await client.ask(.code(code), as: phone, isFirst: true)
        defer { conversation.close() }
        server.desk.answer(allows: true)
        return try await conversation.allowed()
    }

    static func living() -> FakeContents {
        var contents = FakeContents()
        contents.pace = .milliseconds(1)
        contents.settings["m1"] = FakeContents.usualSettings(
            name: "Debian", cpuCount: 4, memoryBytes: 8 << 30, diskBytes: 64 << 30)
        return contents
    }

    func link(
        _ contents: FakeContents = living(), keys: MemoryKeys? = nil
    ) async throws -> (server: TLSMac, link: any MacLink) {
        let keys = try keys ?? MemoryKeys()
        let server = try await TLSMac(contents: contents)
        let mac = try await pair(server, keys)
        return (server, try await MacConnector(keys: keys, agent: agent).connect(to: mac).link)
    }

    @Test func anOrderWithOneKeyIsDoneOnce() async throws {
        var contents = Self.living()
        contents.pace = nil
        let (server, link) = try await link(contents)
        defer {
            link.close()
            server.stop()
        }
        let key = OrderKey()
        let first = try await link.carryOut(.machine("m1", .start), key: key)
        #expect(try await link.carryOut(.machine("m1", .start), key: key) == first)
        #expect(server.mac.api.startCount == 1)
        _ = try await link.carryOut(.machine("m1", .start), key: OrderKey())
        #expect(server.mac.api.startCount == 2)
    }

    @Test func whatTheMacSaysOfItsActionsArrives() async throws {
        let (server, link) = try await link()
        defer {
            link.close()
            server.stop()
        }
        let machine = try #require(try await link.machines().first)
        #expect(machine.canDo(.shutDown) && !machine.canDo(.start))
        #expect(
            machine.action(.delete)?.needsConfirmation == true && machine.action(.clone)?.needsConfirmation == false)
        #expect(machine.action(.delete)?.problem?.title == "“Debian” is running. Shut it down first.")
    }

    @Test func aJobIsReadUntilItEnds() async throws {
        let (server, link) = try await link()
        defer {
            link.close()
            server.stop()
        }
        guard case .job(let started) = try await link.carryOut(.machine("m1", .shutDown), key: OrderKey()) else {
            throw CancellationError()
        }
        #expect(started.isRunning && started.kind == .shutDown && started.machineID == "m1")
        #expect(try await eventually { (try? await link.job(started.id))?.state == .succeeded })
        #expect(try await link.machine("m1").summary.state == .off)
        #expect(try await link.jobs().map(\.id) == [started.id])
    }

    @Test func aRevertIsSignedAndSavesFirst() async throws {
        let (server, link) = try await link()
        defer {
            link.close()
            server.stop()
        }
        let list = try await link.snapshots(of: "m1")
        #expect(list.savesFirst == .diskAndMemory && list.turnsOff && list.snapshots.count == 3)
        _ = try await link.carryOut(
            .machine("m1", .revert(snapshotID: "s2", savesFirst: list.savesFirst)), key: OrderKey())
        #expect(server.mac.transport.requests.last?.headerFields[.signature] != nil)
        #expect(try await eventually { (try? await link.snapshots(of: "m1"))?.snapshots.count == 4 })
    }

    @Test func aPersonWhoCancelsSendsNothing() async throws {
        var keys = try MemoryKeys()
        keys.confirms = { throw KeyFailure.cancelled }
        let (server, link) = try await link(keys: keys)
        defer {
            link.close()
            server.stop()
        }

        await #expect(throws: MacFailure.keys(.cancelled)) {
            _ = try await link.carryOut(.machine("m1", .forceStop), key: OrderKey())
        }
        #expect(server.mac.transport.requests.allSatisfy { $0.headerFields[.signature] == nil })
        #expect(try await link.machine("m1").summary.state == .running)
    }

    @Test func aDeviceWithANewPasscodeConfirmsOnceTheMacAllowsIt() async throws {
        let old = try MemoryKeys(hasPasscode: false)
        let server = try await TLSMac(contents: Self.living())
        let mac = try await pair(server, old)
        let keys = old.withNewPasscode()
        let connector = MacConnector(keys: keys, agent: agent)
        let before = try await connector.connect(to: mac).link
        await #expect(throws: MacFailure.cannotConfirm) {
            _ = try await before.carryOut(.machine("m1", .forceStop), key: OrderKey())
        }
        before.close()

        let conversation = try await PairingClient(keys: keys, agent: agent).ask(.again(mac), as: phone, isFirst: false)
        #expect(conversation.digits.isEmpty)
        server.desk.answer(allows: true)
        #expect(try await conversation.allowed().id == mac.id)
        conversation.close()
        let after = try await connector.connect(to: mac).link
        defer { after.close() }
        _ = try await after.carryOut(.machine("m1", .forceStop), key: OrderKey())
        #expect(try await eventually { (try? await after.machine("m1"))?.summary.state == .off })
    }

    @Test func settingsChangeWithTheirTag() async throws {
        let (server, link) = try await link()
        defer {
            link.close()
            server.stop()
        }
        let settings = try await link.settings(of: "m1")
        #expect(settings.cpuCount?.setting.isEditable == false && settings.name.isEditable)
        #expect(settings.network?.choices.map(\.kind) == [.sharedWithMac, .vpnCompatible, .network, .hostOnlyNetwork])
        let changed = try await link.change(SettingsChange(name: "Trixie"), of: "m1", tag: settings.tag)
        #expect(changed.name.value == "Trixie" && changed.tag != settings.tag)
        await #expect {
            _ = try await link.change(SettingsChange(sound: false), of: "m1", tag: settings.tag)
        } throws: { ($0 as? MacFailure)?.isRefusal(MacProblem.changedSinceShown) == true }
    }

    // Else a newer word of the document stays in the Mac's English.
    @Test func everyWordOfTheDocumentIsKnown() {
        typealias Schemas = Components.Schemas
        #expect(
            Set(ActivityStep.Event.allCases.map(\.rawValue))
                == Set(Schemas.ActivityStep.EventPayload.Value1Payload.allCases.map(\.rawValue)))
        #expect(
            Set(MachineSnapshot.Occasion.Kind.allCases.map(\.rawValue))
                == Set(Schemas.SnapshotOccasion.KindPayload.Value1Payload.allCases.map(\.rawValue)))
    }

    // The keeper and the client together.
    @Test func theLibraryFollowsAJobAndACreation() async throws {
        let keys = try MemoryKeys()
        var contents = Self.living()
        contents.catalog = [
            .init(
                id: "debian", title: "Debian 13", kind: .init(.system), isAvailable: true, password: .init(.notAsked),
                takesUserName: false)
        ]
        let server = try await TLSMac(contents: contents)
        let mac = try await pair(server, keys)
        let library = MacLibrary(
            store: MemoryStore([mac]), connector: MacConnector(keys: keys, agent: agent), paths: FakePaths())
        await library.start()
        var updates = library.updates.makeAsyncIterator()
        while let contents = await updates.next(), contents.first?.isCurrent != true {}

        _ = try await library.carryOut(
            .create(NewMachine(systemID: "debian", name: "build")), on: mac.id, key: OrderKey())
        while let contents = await updates.next(), contents.first?.creations.first?.name != "build" {}
        while let mac = await updates.next()?.first,
            !mac.creations.isEmpty || mac.machines?.contains(where: { $0.name == "build" }) != true
        {}
        await library.stop()
    }
}
