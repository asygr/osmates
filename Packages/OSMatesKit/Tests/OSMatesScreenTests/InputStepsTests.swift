import OSMatesApplication
import OSMatesDomain
import OSMatesScreenWire
import OSMatesTesting
import Testing

@testable import OSMatesScreen

@Suite struct InputStepsTests {
    private let screen = FakeScreenMachine.shown(width: 1920, height: 1200)
    private let frame = FakeScreenMachine.shown(width: 1920, height: 1200).displays[0].frame

    private func pointer(_ buttons: PointerButtons, _ x: Int, _ y: Int, on display: UInt8 = 0) -> ScreenInput {
        .pointer(
            display: display, buttons: buttons, x: ScreenWire.place(ofPixel: x, side: 1920),
            y: ScreenWire.place(ofPixel: y, side: 1200))
    }

    @Test func aPointersStateBecomesMovesPressesAndReleases() {
        var steps = InputSteps()
        let (one, two) = (DisplayPoint(x: 1919, y: 1199), DisplayPoint(x: 0, y: 7))
        #expect(steps.steps(for: pointer([], 1919, 1199), on: screen) == [.action(.move(to: one), on: nil)])
        #expect(
            steps.steps(for: pointer([.left, .back], 1919, 1199), on: screen) == [
                .action(.buttonDown(.left, at: one), on: frame), .action(.buttonDown(.back, at: one), on: frame),
            ])
        #expect(steps.steps(for: pointer([.left, .back], 0, 7), on: screen) == [.action(.move(to: two), on: nil)])
        #expect(
            steps.steps(for: pointer([.back, .right], 0, 7), on: screen) == [
                .action(.buttonUp(.left, at: two), on: nil), .action(.buttonDown(.right, at: two), on: frame),
            ])
        #expect(steps.steps(for: pointer([], 0, 7, on: 3), on: screen).isEmpty)
    }

    @Test func aButtonGoesUpOnTheDeviceItWentDownOn() {
        var steps = InputSteps()
        let point = DisplayPoint(x: 10, y: 10)
        _ = steps.steps(for: pointer(.left, 10, 10), on: screen)
        #expect(
            steps.steps(for: .pointerRelative(buttons: [.right], dx: 3, dy: -4), on: screen) == [
                .mouse(MouseReport(deltaX: 3, deltaY: -4)), .action(.buttonUp(.left, at: point), on: nil),
                .mouse(MouseReport(buttons: [.right])),
            ])
        #expect(
            steps.steps(for: pointer([], 20, 10), on: screen)
                == [.mouse(MouseReport()), .action(.move(to: DisplayPoint(x: 20, y: 10)), on: nil)])
    }

    @Test func aMachineWithoutAMouseGetsAPlace() {
        var steps = InputSteps()
        var plain = screen
        plain.takesRelativePointer = false
        #expect(
            steps.steps(for: .pointerRelative(buttons: [], dx: -2000, dy: 5), on: plain)
                == [.action(.move(to: DisplayPoint(x: 0, y: 605)), on: nil)])
        #expect(
            steps.steps(for: .pointerRelative(buttons: .left, dx: 1, dy: 0), on: plain)
                == [.action(.buttonDown(.left, at: DisplayPoint(x: 1, y: 605)), on: frame)])
    }

    @Test func aWheelTurnsByWhatTheGuestTakes() {
        var steps = InputSteps()
        let middle = DisplayPoint(x: 960, y: 600)
        #expect(
            steps.steps(for: .scroll(dx: 0, dy: 30), on: screen)
                == [.action(.scroll(at: middle, deltaX: 0, deltaY: 0.25, modifiers: []), on: nil)])
        var coarse = screen
        coarse.scrollStep = 1
        #expect(steps.steps(for: .scroll(dx: 0, dy: 100), on: coarse).isEmpty)
        #expect(
            steps.steps(for: .scroll(dx: 0, dy: 100), on: coarse)
                == [.action(.scroll(at: middle, deltaX: 0, deltaY: 1, modifiers: []), on: nil)])
        #expect(steps.steps(for: .scroll(dx: 0, dy: -119), on: coarse).isEmpty, "80 left over don't count backwards")
        #expect(steps.steps(for: .scroll(dx: 0, dy: -1), on: coarse).count == 1)
    }

    // The tablet's wheel would bring the pointer back to where the tablet last was.
    @Test func aWheelAfterTheMouseIsTheMouses() {
        var steps = InputSteps()
        _ = steps.steps(for: .pointerRelative(buttons: [], dx: 1, dy: 0), on: screen)
        #expect(steps.steps(for: .scroll(dx: 120, dy: 0), on: screen) == [.mouse(MouseReport(wheelX: 1))])
    }

    @Test func aUsageWithoutAKeyIsLeftOut() {
        var steps = InputSteps()
        #expect(steps.steps(for: .key(usage: 0x04, isDown: true), on: screen) == [.action(.keyDown(.a), on: nil)])
        #expect(
            steps.steps(for: .key(usage: 0xE7, isDown: false), on: screen) == [.action(.keyUp(.rightCommand), on: nil)])
        #expect(steps.steps(for: .key(usage: 0xA8, isDown: true), on: screen).isEmpty)
        for key in Key.allCases {
            let usage = UInt16(KeyboardUsage.of(key))
            #expect(KeyboardUsage.key(of: usage, offersAndroid: true) == key)
            #expect((KeyboardUsage.key(of: usage, offersAndroid: false) == nil) == Key.androidButtons.contains(key))
        }
    }
}
