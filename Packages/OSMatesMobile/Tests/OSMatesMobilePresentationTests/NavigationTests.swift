import OSMatesMobileDomain
import Testing

@testable import OSMatesMobilePresentation

@Suite struct NavigationTests {
    let navigation = Navigation()
    let ubuntu = MachineReference(macID: "studio", machineID: "ubuntu")
    let windows = MachineReference(macID: "studio", machineID: "windows")

    @Test func aMachineChosenInOneWidthIsChosenInTheOther() {
        navigation.listRow = .machine(ubuntu)
        #expect(navigation.sidebarRow == .machine(ubuntu))

        navigation.sidebarRow = .machine(windows)
        #expect(navigation.listRow == .machine(windows) && navigation.tab == .machines)
    }

    @Test func settingsKeepsTheMachineBesideIt() {
        navigation.sidebarRow = .machine(ubuntu)
        navigation.sidebarRow = .tab(.settings)
        #expect(navigation.tab == .settings && navigation.sidebarRow == .tab(.settings))
        #expect(navigation.listRow == .machine(ubuntu))

        navigation.tab = .machines
        #expect(navigation.sidebarRow == .machine(ubuntu))
    }

    @Test func aMachineChosenFromSettingsLeavesSettings() {
        navigation.tab = .settings
        navigation[pagesOf: .settings] = [.about]
        navigation.sidebarRow = .machine(ubuntu)
        #expect(navigation.tab == .machines && navigation[pagesOf: .settings] == [.about])
    }

    @Test func onlyTheListGoesBackToNoMachine() {
        navigation.sidebarRow = .machine(ubuntu)
        navigation.sidebarRow = nil
        #expect(navigation.machine == ubuntu)
        navigation.listRow = nil
        #expect(navigation.machine == nil && navigation.sidebarRow == .tab(.machines))
    }

    @Test func theMachineIsRestored() {
        navigation.machine = ubuntu
        let saved = navigation.savedMachine
        let later = Navigation()
        later.savedMachine = saved
        #expect(later.machine == ubuntu)
        later.savedMachine = ""
        #expect(later.machine == nil)
    }

    @Test func aMachineGoesWithItsMac() {
        navigation.machine = ubuntu
        navigation.leaveMachine(ofMacsBut: nil)
        navigation.leaveMachine(ofMacsBut: ["studio"])
        #expect(navigation.machine == ubuntu)
        navigation.leaveMachine(ofMacsBut: ["other"])
        #expect(navigation.machine == nil)
    }

    @Test func anotherMachineHasNoPagesOfTheLastOne() {
        navigation.machine = ubuntu
        navigation[pagesOf: .machines] = [.screen(ubuntu)]
        navigation.machine = ubuntu
        #expect(navigation[pagesOf: .machines] == [.screen(ubuntu)])
        navigation.machine = windows
        #expect(navigation[pagesOf: .machines].isEmpty)
    }

    @Test func aFullScreenGoesWithItsMac() {
        navigation.fullScreen = ubuntu
        navigation.leaveMachine(ofMacsBut: ["studio"])
        #expect(navigation.fullScreen == ubuntu)
        navigation.leaveMachine(ofMacsBut: ["other"])
        #expect(navigation.fullScreen == nil)
    }

    @Test func nothingOfTheOldMacsIsLeft() {
        navigation.machine = ubuntu
        navigation[pagesOf: .settings] = [.mac("studio")]
        navigation.search = "ubuntu"
        navigation.leaveMacs()
        #expect(navigation.machine == nil && navigation[pagesOf: .settings].isEmpty && navigation.search.isEmpty)
    }

    @Test func aQuestionOpensOverAnythingAndLeavesTheMachine() {
        let question = QuestionReference(macID: "studio", questionID: "q1")
        navigation.sidebarRow = .machine(ubuntu)
        navigation.fullScreen = ubuntu
        navigation.open(question)
        #expect(navigation.fullScreen == nil && navigation.sidebarRow == .tab(.questions))
        #expect(navigation[pagesOf: .questions] == [.question(question)] && navigation.machine == ubuntu)
        navigation.open(OpenedPlace.questions)
        #expect(navigation[pagesOf: .questions].isEmpty && navigation.sidebarRow == .tab(.questions))
    }
}
