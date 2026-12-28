import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import OSMatesTesting
import Testing

// New Machine's list and what its page leaves to Customize… (ADR-0258).
@MainActor
@Suite(.timeLimit(.minutes(1))) struct CreatorSystemsTests {
    private func makeModel() async throws -> MachineCreatorModel {
        try await MachineCreatorModelTests().makeModel()
    }

    @Test func listsEachDistributionOnceWithItsDesktopFirst() async throws {
        let model = try await makeModel()

        #expect(
            model.systems.map(\.id) == [
                "Ubuntu", "Debian", "Fedora", "Omarchy", "CentOS Stream", "openSUSE Leap", "freebsd-15.1",
                "linux-file", "macos", "macos-file", "windows", "android",
                "import",
            ])
        let choices = Dictionary(uniqueKeysWithValues: model.systems.map { ($0.id, $0.choices.map(\.id)) })
        #expect(choices["Ubuntu"] == ["ubuntu-26.04-desktop", "ubuntu-26.04", "ubuntu-26.04-server-iso"])
        #expect(choices["Debian"] == ["debian-13-desktop", "debian-13"])
        #expect(choices["linux-file"] == ["linux-iso", "linux"])
        #expect(Set(model.systems.flatMap(\.choices)) == Set(model.choices), "no choice is lost")
        #expect(
            CreatorSystem.Group.allCases.map { group in model.systems.filter { $0.group == group }.map(\.id).count }
                == [7, 1, 2, 3])
    }

    @Test func opensWithTheFirstSystemsForm() async throws {
        let model = try await makeModel()
        #expect(model.selectedRow == nil)

        model.selectFirst()

        #expect(model.step == .configure && model.selectedRow == "Ubuntu")
        #expect(model.choice?.id == "ubuntu-26.04-desktop")
        model.select(row: "windows")
        model.selectFirst()
        #expect(model.selectedRow == "windows", "a chosen system stays")
    }

    @Test func aChosenRowKeepsItsForm() async throws {
        let model = try await makeModel()
        model.select(row: "Debian")
        model.choose(id: "debian-13")
        model.name = "typed"

        model.select(row: "Debian")

        #expect(model.choice?.id == "debian-13" && model.name == "typed")
        model.select(row: "Fedora")
        #expect(model.selectedSystem?.id == "Fedora" && model.name != "typed")
    }

    // A desktop and Windows sign in with the password, and macOS takes it; a server's is under Customize….
    @Test func asksForAPasswordOnlyWhereTheSystemTakesOne() async throws {
        let model = try await makeModel()
        for (id, asks) in [
            ("ubuntu-26.04-desktop", true), ("omarchy", true), ("windows", true), ("debian-13", false),
            ("linux", false), ("linux-iso", false), ("import", false),
        ] {
            model.choose(id: id)
            #expect(model.asksPassword == asks, "\(id)")
        }
    }

    @Test func thePageShowsTheProblemsOfWhatItDoesNotAsk() async throws {
        let model = try await makeModel()
        model.choose(id: "debian-13")
        #expect(model.hiddenProblems.isEmpty)

        model.name = ""
        #expect(model.hiddenProblems.allSatisfy { $0.field != .name })
        model.name = "server"
        model.editHostName("Not A Host")
        #expect(model.hiddenProblems.map(\.field) == [.hostName])
        model.choose(id: "ubuntu-26.04-desktop")
        #expect(model.problems.contains { $0.field == .password })
        #expect(model.hiddenProblems.isEmpty, "the page has the password's own")
    }

    // A file opened over a form takes its place only while nothing is typed there.
    @Test func onlyAFormAsItWasFilledIsUntouched() async throws {
        let model = try await makeModel()
        model.selectFirst()
        #expect(model.isUntouched)

        model.password = "secret"
        #expect(!model.isUntouched)
        model.password = ""
        #expect(model.isUntouched)
        model.name = "typed"
        #expect(!model.isUntouched)
    }

    // Half a checksum is no value of the request yet.
    @Test func whatDoesNotReadAsAValueYetIsKept() async throws {
        let model = try await makeModel()
        model.choose(id: "linux")
        #expect(model.isUntouched)

        model.imageInput = .url
        model.checksum = "sha256:abc"

        #expect(!model.isUntouched)
    }

    @Test func anotherEditionKeepsWhatThePersonChanged() async throws {
        let model = try await makeModel()
        model.choose(id: "debian-13-desktop")
        model.name = "build"
        model.egressMode = .blocked
        model.addShare(folder: URL(filePath: "/Users/me/Sites"))
        model.cpuCount += 1
        let cpuCount = model.cpuCount

        model.chooseVariant(id: "debian-13")

        #expect(model.choice?.id == "debian-13" && model.name == "build" && model.hostName == "build")
        #expect(model.egressMode == .blocked && model.shares.map(\.name) == ["Sites"] && model.cpuCount == cpuCount)
        #expect(model.memorySize == model.template?.defaults.memorySize)
        #expect(!model.isUntouched)
    }

    // 4 GB is the server's own, and stays the person's on the way back.
    @Test func anEditionsOwnSizeDoesNotEndAnEdit() async throws {
        let model = try await makeModel()
        model.choose(id: "ubuntu-26.04-desktop")
        let server = try #require(model.choices.first { $0.id == "ubuntu-26.04" }?.template.defaults.memorySize)
        #expect(model.memorySize != server)
        model.memorySize = server

        model.chooseVariant(id: "ubuntu-26.04")
        model.chooseVariant(id: "ubuntu-26.04-desktop")

        #expect(model.memorySize == server)
    }

    @Test func anotherEditionKeepsTheDisplayAndTheEngineItTakes() async throws {
        let model = try await makeModel()
        model.choose(id: "debian-13-desktop")
        let display = DisplaySpec(width: 1920, height: 1200)
        model.display = display
        model.acceleratedGraphics = false
        model.engine = .hypervisor

        model.chooseVariant(id: "debian-13")
        #expect(model.display == display && model.engine == .hypervisor && model.acceleratedGraphics == false)

        model.display = nil
        model.chooseVariant(id: "debian-13-desktop")
        #expect(model.display == model.template?.display, "a desktop has a display")
    }

    // Each system's form keeps the user-data, so a file opened over it would lose it.
    @Test func userDataIsAnEditInEveryEdition() async throws {
        let model = try await makeModel()
        model.choose(id: "debian-13-desktop")
        model.chooseUserData(Data("#cloud-config\n".utf8), named: "setup.yaml")

        model.chooseVariant(id: "debian-13")

        #expect(model.userData != nil && !model.isUntouched)
    }

    @Test func anotherEditionOfAnUntouchedFormIsUntouched() async throws {
        let model = try await makeModel()
        model.choose(id: "ubuntu-26.04-desktop")

        model.chooseVariant(id: "ubuntu-26.04")

        #expect(model.isUntouched)
    }

    @Test func anotherSystemStartsOnTheStartupVolume() async throws {
        let model = try await makeModel()
        model.choose(id: "debian-13")
        model.volume = "external"

        model.select(row: "import")

        #expect(model.volume == nil)
    }
}
