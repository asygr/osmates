import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization
import Testing

@testable import OSMatesHypervisor

// What a remote screen asks of a machine on the engine.
@Suite(.timeLimit(.minutes(1))) struct HypervisorMachineScreenTests {
    private let frames = HypervisorMachineFrameTests()

    @Test func theViewersMouseGoesThroughItsGate() async throws {
        defer { try? FileManager.default.removeItem(at: frames.folder) }
        let machine = try frames.machine()
        USBInputTests.configureAll(machine.input)
        let gate = ViewInputGate()
        let deadline = gate.deadline(at: .now + .seconds(10))
        let report = MouseReport(deltaX: 3, deltaY: 4, buttons: [.left])

        try await machine.performViewPointer(report, deadline: deadline)
        #expect(
            USBInputTests.drain(machine.input.mouse) == [USBInput.mouseReport(buttons: 1, deltaX: 3, deltaY: 4)])
        gate.close()
        await #expect(throws: InputError.inputExpired) {
            try await machine.performViewPointer(report, deadline: deadline)
        }
        #expect(USBInputTests.drain(machine.input.mouse).isEmpty)
    }

    // A viewer's scrolls go to the tablet or the mouse, so the coarser of the two counts.
    @Test func itScrollsByTheCoarserWheel() async throws {
        defer { try? FileManager.default.removeItem(at: frames.folder) }
        let machine = try frames.machine()
        USBInputTests.configureAll(machine.input)
        #expect(await machine.scrollStep == 1)
        USBInputTests.setFineWheels(machine.input.tablet)
        #expect(await machine.scrollStep == 1)
        USBInputTests.setFineWheels(machine.input.mouse)
        #expect(await machine.scrollStep == 1.0 / 120)
        let (takesRelative, showsPointer) = await (machine.takesRelativePointer, machine.viewsShowPointer)
        #expect(takesRelative && showsPointer)
        #expect(await machine.soundFeed() != nil)
    }

    // Android draws no pointer, so a viewer has to show its own.
    @Test func aTouchscreensPicturesHaveNoPointer() async throws {
        defer { try? FileManager.default.removeItem(at: frames.folder) }
        let machine = try frames.machine(system: .android)
        #expect(await !machine.viewsShowPointer)
        #expect(await !machine.takesRelativePointer)
    }
}
