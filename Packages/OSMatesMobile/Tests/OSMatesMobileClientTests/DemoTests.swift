import OSMatesFakeMac
import OSMatesMobileApplication
import OSMatesMobileClient
import OSMatesMobileDemo
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesMobileKeys
import OSMatesMobileTerminal
import OSMatesScreenWire
import Testing

@Suite(.timeLimit(.minutes(1))) struct DemoTests {
    let demo: DemoMac

    init() throws { demo = try DemoMac(name: "Demo Mac", agent: agent) { _ in } }

    @Test func everyMachineOfTheDemoOpens() async throws {
        let connection = try await demo.connect(to: demo.paired)
        let machines = try await connection.link.machines()

        #expect(connection.details.name == "Demo Mac")
        #expect(machines.map(\.system) == [.linux, .macOS, .linux, .linux, .windows])
        for machine in machines {
            #expect(try await connection.link.machine(machine.id).summary == machine)
            let usage = try await connection.link.usage(of: machine.id)
            #expect(usage.diskBytes == machine.diskBytes && usage.usedBytes < usage.diskBytes)
        }
    }

    @Test func whatIsOnHasAPicture() async throws {
        let link = try await demo.connect(to: demo.paired).link

        for machine in try await link.machines() where machine.state.isOn {
            let picture = try #require(try await link.picture(of: machine.id, unlessTagged: nil), "\(machine.name)")
            #expect(picture.png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        }
    }

    @Test func aScreenOfTheDemoStreams() async throws {
        let link = try await demo.connect(to: demo.paired).link
        defer { link.close() }
        let channel = try await link.openScreen(of: "ubuntu")
        guard case .displays? = try HostMessage.decode(try await channel.receive()) else {
            Issue.record("no displays")
            return
        }
        await #expect(throws: MacFailure.self) { _ = try await link.openScreen(of: "server") }
    }

    @Test func filesAndATerminalOfTheDemoOpen() async throws {
        let link = try await demo.connect(to: demo.paired).link
        defer { link.close() }
        let files = try await link.files(in: MachinePlace(.downloads), of: "ubuntu", after: nil).files
        #expect(files.map(\.name) == ["reports", "build.log", "nightly.tar.gz", "screenshot.png"])
        let shells = SSHShells(keys: try MemoryKeys())
        let route = try await link.openTerminal(of: "ubuntu", for: try await shells.publicKey())
        let shell = try await shells.open(route, size: TerminalSize(columns: 80, rows: 24))
        var output = ""
        while !output.contains("$ ") { output += String(decoding: try await shell.read(), as: UTF8.self) }
        #expect(output.contains("ubuntu-dev"))
        shell.close()
    }

    @Test func aMachineWithoutAPictureIsARefusal() async throws {
        let link = try await demo.connect(to: demo.paired).link

        await #expect { _ = try await link.picture(of: "server", unlessTagged: nil) } throws: { error in
            if case .refused(let problem) = error as? MacFailure { problem.code == "noPicture" } else { false }
        }
    }

    @Test func theDemosQuestionsCanBeAnswered() async throws {
        let link = try await demo.connect(to: demo.paired).link
        demo.ask(.laterKind)
        for question in try await link.questions() where question.isWaiting(at: .now) {
            #expect(question.canBeAllowedHere == (question.id != "useCamera"))
            let allow = question.canBeAllowedHere
            let answer = try await demo.signer.sign(
                QuestionAnswer(
                    isAllowed: allow, scopes: allow ? Set(question.access?.needed.map(\.id) ?? []) : [],
                    duration: allow ? question.durations.first?.id : nil),
                to: question, of: demo.paired, isConfirmed: allow)
            #expect(try await link.send(answer).closing?.by == .thisDevice)
        }
        #expect(try await link.questions().count == 3)
    }
}
