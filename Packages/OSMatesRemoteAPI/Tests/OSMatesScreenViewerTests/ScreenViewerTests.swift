import CoreGraphics
import Foundation
import OSMatesFakeMac
import OSMatesScreenWire
import Testing

@testable import OSMatesScreenViewer

@MainActor @Suite(.timeLimit(.minutes(1))) struct ScreenViewerTests {
    let renderer = FakeRenderer()
    let speaker = FakeSpeaker()

    func viewer(_ opener: Opener, silence: Duration = .seconds(30)) -> ScreenViewer {
        var timing = ScreenViewer.Timing()
        timing.firstDelay = .milliseconds(20)
        timing.longestDelay = .milliseconds(40)
        timing.keyFrameWait = 0
        let viewer = ScreenViewer(
            renderer: renderer, sound: speaker, clock: ContinuousClock(), timing: timing,
            connectionTiming: .init(ping: .milliseconds(40), stall: .milliseconds(200), silence: silence)
        ) { () throws(ScreenViewer.OpenFailure) in try opener.open() }
        viewer.setSize(.init(width: 1170, height: 731), framesPerSecond: 60)
        return viewer
    }

    func live(_ screen: FakeScreen, _ opener: Opener? = nil) async throws -> ScreenViewer {
        let viewer = viewer(opener ?? Opener(.success(screen)))
        viewer.start()
        #expect(try await eventually { viewer.phase == .live && screen.messages.count >= 2 })
        return viewer
    }

    // MARK: - Pictures

    @Test func theFirstMessagesAreTheViewAndTheAnswerToTheMark() async throws {
        let screen = FakeScreen(displays: [display])
        let viewer = try await live(screen)

        #expect(
            screen.messages.contains(
                .view(
                    ViewRequest(
                        codecs: [.h264, .hevc], frameRate: 60, wantsSound: false,
                        displays: [.init(id: 0, width: 1170, height: 731)]))))
        #expect(screen.messages.contains { if case .markSeen(1, _) = $0 { true } else { false } })
        #expect(viewer.displayID == 0 && !viewer.hasPicture)
    }

    @Test func everyFrameIsAnsweredInOrder() async throws {
        let screen = FakeScreen(displays: [display])
        let viewer = try await live(screen)
        screen.send(frame(1))
        screen.send(frame(2, isKey: false))

        #expect(try await eventually { viewer.hasPicture && done(screen) == [1, 2] })
        #expect(renderer.frames == [1, 2])
        viewer.pause()
        #expect(viewer.phase == .paused && viewer.hasPicture && screen.isClosed)
    }

    @Test func aFrameThatCantBeShownAsksForAKeyFrame() async throws {
        let screen = FakeScreen(displays: [display])
        let viewer = try await live(screen)
        renderer.shows = false
        screen.send(frame(1))

        #expect(try await eventually { screen.messages.contains(.keyFrame(display: 0)) })
        #expect(!viewer.hasPicture)
        #expect(
            screen.messages.contains { if case .frameDone(0, 1, false, _) = $0 { true } else { false } })
    }

    @Test func anotherDisplayIsAskedForAndTheOldOnesFramesArentShown() async throws {
        let screen = FakeScreen(displays: [display, second])
        let viewer = try await live(screen)
        viewer.show(display: 1)
        screen.send(frame(1))
        screen.send(frame(1, on: 1))

        #expect(try await eventually { viewer.hasPicture })
        #expect(renderer.frames == [1] && renderer.clearCount == 1)
        #expect(done(screen).count == 2)
        #expect(views(screen).last?.displays.map(\.id) == [1])
        viewer.show(display: 9)
        #expect(viewer.displayID == 1)
    }

    @Test func aDisplayThatGoesLeavesThePrimaryOne() async throws {
        let screen = FakeScreen(displays: [display, second])
        let viewer = try await live(screen)
        viewer.show(display: 1)
        screen.send(.displays([display]))
        #expect(try await eventually { viewer.displayID == 0 })
        #expect(try await eventually { views(screen).last?.displays.map(\.id) == [0] })
    }

    @Test func soundComesOnlyOnceItIsOn() async throws {
        let screen = FakeScreen(displays: [display])
        let viewer = try await live(screen)
        screen.send(.sound(microseconds: 0, packet: Data([1])))
        // It comes after the packet, so the viewer took that one too.
        screen.set(noPicture: 1)
        #expect(try await eventually { viewer.noPicture == 1 })
        #expect(speaker.packets.isEmpty)
        viewer.setSound(true)
        #expect(try await eventually { views(screen).last?.wantsSound == true })
        screen.send(.sound(microseconds: 20_000, packet: Data([2])))
        #expect(try await eventually { speaker.packets == [Data([2])] })
    }

    @Test func theReasonForNoPictureIsKept() async throws {
        let screen = FakeScreen(displays: [display])
        let viewer = try await live(screen)
        screen.set(noPicture: NoPicture.locked.rawValue)
        #expect(try await eventually { viewer.noPicture == NoPicture.locked.rawValue })
    }

    // MARK: - Input

    @Test func nothingIsSentWhileTheMachineTakesNoInput() async throws {
        let screen = FakeScreen(displays: [display], takesInput: false)
        let viewer = try await live(screen)
        #expect(!viewer.takesInput)
        viewer.press([KeyUsage.return])
        viewer.movePointer(to: CGPoint(x: 5, y: 5))
        viewer.click(.left)
        viewer.type(ScreenInput.typing("a"))
        viewer.scroll(dx: 0, dy: 120)
        screen.set(takesInput: true)
        #expect(try await eventually { viewer.takesInput })
        viewer.press([KeyUsage.escape])

        #expect(try await eventually { screen.inputs.count == 2 })
        #expect(screen.inputs == ScreenInput.tapping(KeyUsage.escape))
    }

    @Test func nothingIsSentOnceControlEnds() async throws {
        let screen = FakeScreen(displays: [display])
        let viewer = try await live(screen)
        #expect(try await eventually { viewer.takesInput })
        // The machine is slow, so most of this waits here.
        screen.set(answersInput: false)
        for index in 0..<100 { viewer.press([UInt16(4 + index % 20)]) }
        #expect(screen.inputs.count == ScreenWire.maximumUnansweredInputs)
        viewer.stopInput()
        #expect(!viewer.takesInput)
        viewer.press([KeyUsage.return])
        screen.send(.inputDone(through: 64))
        #expect(try await pinged(screen))
        #expect(screen.inputs.count == ScreenWire.maximumUnansweredInputs)

        viewer.resumeInput()
        viewer.press([KeyUsage.escape])
        #expect(try await eventually { screen.inputs.count == 66 })
    }

    @Test func aRefusedReturnLetsGoOfWhatWasHeld() async throws {
        let screen = FakeScreen(displays: [display])
        let viewer = try await live(screen)
        #expect(try await eventually { viewer.takesInput })
        viewer.key(KeyUsage.shift, isDown: true)
        viewer.setButtons(.left)
        viewer.stopInput()
        viewer.key(KeyUsage.shift, isDown: false)
        viewer.setButtons([])
        #expect(try await pinged(screen))
        #expect(screen.inputs.count == 2)

        viewer.resumeInput()
        #expect(screen.inputs.count == 4)
        #expect(screen.inputs[2] == .key(usage: KeyUsage.shift, isDown: false))
        #expect(screen.inputs[3].buttons == [])
        viewer.key(KeyUsage.shift, isDown: true)
        #expect(screen.inputs.count == 5)
    }

    @Test func theMacsWordEndsInputToo() async throws {
        let screen = FakeScreen(displays: [display])
        let viewer = try await live(screen)
        #expect(try await eventually { viewer.takesInput })
        viewer.key(KeyUsage.shift, isDown: true)
        screen.set(takesInput: false)
        #expect(try await eventually { !viewer.takesInput })
        viewer.key(KeyUsage.shift, isDown: false)
        #expect(screen.inputs == [.key(usage: KeyUsage.shift, isDown: true)])
        // It is a new press after that.
        screen.set(takesInput: true)
        #expect(try await eventually { viewer.takesInput })
        viewer.key(KeyUsage.shift, isDown: true)
        #expect(screen.inputs.count == 2)
    }

    @Test func aCombinationGoesDownInOrderAndUpInTheOther() async throws {
        let screen = FakeScreen(displays: [display])
        let viewer = try await live(screen)
        #expect(try await eventually { viewer.takesInput })
        viewer.press([0xE0, 0xE2, 0x4C])
        #expect(
            screen.inputs == [
                .key(usage: 0xE0, isDown: true), .key(usage: 0xE2, isDown: true), .key(usage: 0x4C, isDown: true),
                .key(usage: 0x4C, isDown: false), .key(usage: 0xE2, isDown: false), .key(usage: 0xE0, isDown: false),
            ])
    }

    @Test func whatIsHeldIsLetGo() async throws {
        let screen = FakeScreen(displays: [display])
        let viewer = try await live(screen)
        #expect(try await eventually { viewer.takesInput })
        viewer.key(KeyUsage.control, isDown: true)
        viewer.setButtons(.left)
        viewer.letGo()
        #expect(screen.inputs.count == 4)
        #expect(screen.inputs[2] == .key(usage: KeyUsage.control, isDown: false))
        #expect(screen.inputs[3].buttons == [])
    }

    @Test func thePointerStaysOnItsDisplay() async throws {
        let screen = FakeScreen(displays: [display])
        let viewer = try await live(screen)
        #expect(try await eventually { viewer.takesInput })
        #expect(viewer.pointer.place == CGPoint(x: 960, y: 600))
        viewer.movePointer(to: CGPoint(x: 5000, y: -3))
        #expect(viewer.pointer.place == CGPoint(x: 1919, y: 0))
        guard case .pointer(0, [], let x, let y)? = screen.inputs.first else {
            Issue.record("no pointer")
            return
        }
        #expect(ScreenWire.pixel(at: x, side: 1920) == 1919 && ScreenWire.pixel(at: y, side: 1200) == 0)
    }

    @Test func thePointerLooksAsTheMacSays() async throws {
        let screen = FakeScreen(displays: [display])
        let viewer = try await live(screen)
        #expect(viewer.pointer.look == .own)
        let image = PointerImage(slot: 3, hotX: 1, hotY: 2, png: Data([1]))
        screen.send(.pointerImage(image))
        screen.send(.pointer(display: 0, slot: 3, x: ScreenWire.place(ofPixel: 100, side: 1920), y: 0))
        #expect(try await eventually { viewer.pointer.look == .image(image) })
        #expect(viewer.pointer.place == CGPoint(x: 100, y: 0))
        screen.send(.pointer(display: 0, slot: ScreenWire.pointerInPicture, x: 0, y: 0))
        #expect(try await eventually { viewer.pointer.look == .inPicture })
        screen.send(.pointer(display: 0, slot: ScreenWire.hiddenPointer, x: 0, y: 0))
        #expect(try await eventually { viewer.pointer.look == .hidden })
    }

    // MARK: - What goes wrong

    @Test func aBrokenConnectionOpensAgainAndSaysWhatWasLost() async throws {
        let (first, next) = (FakeScreen(displays: [display]), FakeScreen(displays: [display]))
        let viewer = try await live(first, Opener(.success(first), .failure(.passing), .success(next)))
        first.send(frame(1))
        #expect(try await eventually { viewer.hasPicture && viewer.takesInput })
        first.set(answersInput: false)
        viewer.press([KeyUsage.return])
        first.end(nil)

        #expect(try await eventually { next.messages.contains { if case .view = $0 { true } else { false } } })
        #expect(viewer.didLoseInput && viewer.hasPicture)
        #expect(next.inputs.isEmpty)
    }

    @Test func aPauseLosesNothing() async throws {
        let (first, next) = (FakeScreen(displays: [display]), FakeScreen(displays: [display]))
        let viewer = try await live(first, Opener(.success(first), .success(next)))
        #expect(try await eventually { viewer.takesInput })
        viewer.press([KeyUsage.return])
        viewer.pause()
        viewer.retry()
        #expect(viewer.phase == .paused)
        viewer.start()
        #expect(try await eventually { viewer.phase == .live && viewer.takesInput })
        #expect(first.isClosed && !viewer.didLoseInput && !next.isClosed)
    }

    @Test(arguments: [
        (ScreenClose.machineStopped, ScreenViewer.Ending.machineStopped), (.deviceRemoved, .deviceRemoved),
        (.tooManyViewers, .tooManyViewers), (.malformed, .malformed),
    ]) func someEndsAreFinal(_ code: ScreenClose, _ ending: ScreenViewer.Ending) async throws {
        let screen = FakeScreen(displays: [display])
        let opener = Opener(.success(screen))
        let viewer = try await live(screen, opener)
        screen.end(code)
        #expect(try await eventually { viewer.phase == .ended(ending) })
        #expect(opener.count == 1)
    }

    @Test func aRefusalIsFinalUntilThePersonTriesAgain() async throws {
        let screen = FakeScreen(displays: [display])
        let opener = Opener(.failure(.final), .success(screen))
        let viewer = viewer(opener)
        viewer.start()
        #expect(try await eventually { viewer.phase == .ended(.notOpened) })
        viewer.retry()
        #expect(opener.count == 1)
        viewer.start()
        #expect(try await eventually { viewer.phase == .live })
    }

    @Test func aStalledViewTakesNoInputAndGoesOn() async throws {
        let screen = FakeScreen(displays: [display])
        let viewer = try await live(screen)
        #expect(try await eventually { viewer.takesInput })
        viewer.key(KeyUsage.shift, isDown: true)
        screen.set(stuck: true)
        #expect(try await eventually { viewer.isStalled })
        #expect(viewer.hasControl && !viewer.takesInput)
        viewer.key(KeyUsage.shift, isDown: false)
        viewer.press([KeyUsage.return])
        screen.set(stuck: false)
        #expect(try await eventually { !viewer.isStalled && viewer.takesInput })
        #expect(try await eventually { screen.inputs.count == 2 })
        #expect(screen.inputs.last == .key(usage: KeyUsage.shift, isDown: false))
        #expect(!viewer.didLoseInput)
    }

    @Test func whatWaitsWhenAStallBeginsIsLostAndSaid() async throws {
        let screen = FakeScreen(displays: [display])
        let viewer = try await live(screen)
        #expect(try await eventually { viewer.takesInput })
        screen.set(answersInput: false)
        // The last one there is room for goes down, and its up waits here.
        for _ in 0..<31 { viewer.press([KeyUsage.delete]) }
        viewer.scroll(dx: 0, dy: 1)
        viewer.press([KeyUsage.control, KeyUsage.return])
        #expect(screen.inputs.count == ScreenWire.maximumUnansweredInputs)
        screen.set(stuck: true)
        #expect(try await eventually { viewer.isStalled })
        #expect(viewer.didLoseInput)

        screen.set(stuck: false)
        #expect(try await eventually { viewer.takesInput })
        screen.send(.inputDone(through: 64))
        #expect(try await eventually { screen.inputs.count > ScreenWire.maximumUnansweredInputs })
        #expect(try await pinged(screen))
        #expect(
            screen.inputs.suffix(2) == [
                .key(usage: KeyUsage.control, isDown: true), .key(usage: KeyUsage.control, isDown: false),
            ])
        #expect(screen.inputs.count == ScreenWire.maximumUnansweredInputs + 1)
    }

    @Test func silenceEndsTheView() async throws {
        let (first, next) = (FakeScreen(displays: [display]), FakeScreen(displays: [display]))
        let viewer = viewer(Opener(.success(first), .success(next)), silence: .milliseconds(500))
        viewer.start()
        #expect(try await eventually { viewer.phase == .live })
        first.set(stuck: true)
        #expect(try await eventually { first.isClosed && viewer.phase == .live && !next.messages.isEmpty })
    }

    @Test func whatIsNoMessageEndsTheView() async throws {
        let screen = FakeScreen(displays: [display])
        let viewer = try await live(screen)
        // A type of a later version is skipped.
        screen.send(raw: Data([0x3F, 1]))
        #expect(try await pinged(screen))
        #expect(viewer.phase == .live)
        screen.send(raw: Data([0x03]))
        #expect(try await eventually { viewer.phase == .ended(.malformed) })
        #expect(screen.isClosed)
    }

    // MARK: - The package's own stream

    @Test func theFakeMacsPicturesDecodeAndShow() async throws {
        let screen = FakeScreen(displays: [display], look: look(width: 1920, height: 1200))
        let layer = ScreenLayer()
        layer.layer.frame = CGRect(x: 0, y: 0, width: 390, height: 244)
        let viewer = ScreenViewer(renderer: layer, sound: speaker) {
            () throws(ScreenViewer.OpenFailure) in screen.channel
        }
        viewer.setSize(.init(width: 1170, height: 731), framesPerSecond: 60)
        viewer.start()
        #expect(try await eventually { viewer.hasPicture })
        viewer.type(ScreenInput.typing("ls"))
        #expect(try await eventually { done(screen).count >= 3 })
        #expect(shown(screen).count == done(screen).count)
        // Another size is another configuration, which the decoder takes too.
        viewer.setSize(.init(width: 1920, height: 1200), framesPerSecond: 60)
        let count = done(screen).count
        #expect(try await eventually { done(screen).count >= count + 2 })
        #expect(shown(screen).count == done(screen).count)
    }

    @Test func theFakeMacsSoundIsOpusThatDecodes() throws {
        #expect(FakeSound.chime.count == 30)
        #expect(FakeSound.chime.allSatisfy { (1...ScreenWire.maximumSound).contains($0.count) })
        var decoder = SoundDecoder()
        let loudest = try FakeSound.chime.map { packet in
            let decoded = decoder.samples(of: packet)
            let samples = try #require(decoded)
            let channels = try #require(samples.floatChannelData)
            #expect(samples.format.channelCount == 2 && samples.format.sampleRate == 48_000)
            return (0..<Int(samples.frameLength)).map { abs(channels[0][$0]) }.max() ?? 0
        }
        // Both notes: the second starts at the eleventh packet, louder than the first one's end.
        #expect(loudest[1] > 0.1 && loudest[11] > 0.1)
        #expect(loudest[11] > loudest[9] && loudest[29] < 0.1)
    }

    @Test func theFakeMacsSoundComesAtThePaceItIsHeard() async throws {
        let screen = FakeScreen(displays: [display], look: look(width: 1920, height: 1200))
        let viewer = try await live(screen)
        let start = ContinuousClock.now
        viewer.setSound(true)
        #expect(try await eventually { speaker.packets.count == FakeSound.chime.count })
        #expect(ContinuousClock.now - start >= .milliseconds(20) * (FakeSound.chime.count - 1))
        #expect(speaker.packets == FakeSound.chime)
    }

    // MARK: -

    // Everything sent before was read.
    private func pinged(_ screen: FakeScreen) async throws -> Bool {
        let count = marks(screen)
        screen.mark()
        return try await eventually { marks(screen) > count }
    }

    private func marks(_ screen: FakeScreen) -> Int {
        screen.messages.count { if case .markSeen = $0 { true } else { false } }
    }

    private func views(_ screen: FakeScreen) -> [ViewRequest] {
        screen.messages.compactMap { if case .view(let view) = $0 { view } else { nil } }
    }

    private func done(_ screen: FakeScreen) -> [UInt32] {
        screen.messages.compactMap { if case .frameDone(_, let sequence, _, _) = $0 { sequence } else { nil } }
    }

    private func shown(_ screen: FakeScreen) -> [UInt32] {
        screen.messages.compactMap { if case .frameDone(_, let sequence, true, _) = $0 { sequence } else { nil } }
    }
}
