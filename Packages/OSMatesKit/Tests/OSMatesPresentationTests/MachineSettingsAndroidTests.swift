import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import OSMatesTesting
import Testing

// Machine Settings shows an Android machine what Android has (ADR-0296).
extension MachineSettingsModelTests {
    func phone(_ name: String = "phone") async throws -> MachineConfiguration {
        var machine = try await machine(name)
        machine.operatingSystem = .android
        machine.processor = .standard
        machine.clipboard = .off
        machine.display = .androidPhone
        try await store.update(machine)
        return machine
    }

    @Test func androidHasNoComputersSettings() async throws {
        let model = try await model(try await phone())
        #expect(
            model.isMobile && model.hasCamera && model.hasLocation && model.offersDragAndDrop && model.offersForwards)
        #expect(!model.offersRetina && !model.offersDisplayCount && model.oneDisplayReason == nil)
        #expect(!model.offersClipboard && !model.offersGuestRequests && !model.hasSecurityKey)
    }

    // A running machine keeps its size and takes the new one at its next start, with nothing to warn of.
    @Test func takesATabletForItsNextStart() async throws {
        let machine = try await phone()
        try await run(machine)
        let model = try await model(machine)
        let choices = model.displayChoices(screenWidth: 1512, screenHeight: 982, fittingWidth: 1512, fittingHeight: 945)
        #expect(choices.sizes == [.androidPhone, .androidTablet] && choices.screen == nil && choices.current == nil)

        await model.setDisplay(.androidTablet)

        #expect(model.error(of: .display) == nil && model.displayProblem == nil)
        #expect(try await library.machine(named: "phone").display == .androidTablet)
        #expect(control.displayResizes.isEmpty)
    }

    @Test func aCustomSizeTakesItsDensity() async throws {
        let model = try await model(try await phone())
        var custom = try #require(model.customDisplaySize)
        #expect(custom.pixelsPerInch == "420" && !custom.canChange)
        custom.pixelsPerInch = "700"
        #expect(custom.problem == .outsideDensities(DisplaySpec.androidPixelsPerInchRange) && !custom.canChange)
        custom.pixelsPerInch = "360"
        await model.setDisplay(custom)
        #expect(
            try await library.machine(named: "phone").display
                == DisplaySpec(width: 1080, height: 2400, pixelsPerInch: 360))
    }

    @Test func setsAPlaceAndTurnsItOff() async throws {
        let model = try await model(try await phone())
        var draft = PlaceDraft(model.location)
        #expect(draft.location == nil)
        (draft.latitude, draft.longitude) = ("21,0285", " 105.8542 ")
        await model.setLocation(draft.location)
        let place = MachineLocation.place(latitude: 21.0285, longitude: 105.8542)
        #expect(model.location == place)
        #expect(try await library.machine(named: "phone").guestLocation == place)
        #expect(PlaceDraft(place).latitude == "21.0285")
        await model.setLocation(nil)
        #expect(try await library.machine(named: "phone").guestLocation == nil)
        draft.latitude = "95"
        #expect(draft.location == nil)
    }

    @Test func aCloneStartsWithoutThePlace() async throws {
        var machine = try await phone()
        machine.guestLocation = .place(latitude: 1, longitude: 2)
        try await store.update(machine)
        let clone = try await supervisor.cloneMachine(CloneRequest(source: "phone", name: "copy"))
        #expect(try await library.machine(named: clone.name).guestLocation == nil)
        #expect(try await library.machine(named: "phone").guestLocation != nil)
    }
}
