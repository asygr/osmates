import CoreGraphics
import Foundation
import OSMatesScreenWire
import Observation

@MainActor @Observable public final class ScreenViewer {
    // Why a view didn't open.
    public enum OpenFailure: Error, Hashable, Sendable {
        case passing
        // Another try says the same.
        case final
    }

    public enum Ending: Hashable, Sendable {
        case notOpened, machineStopped, deviceRemoved, tooManyViewers, malformed
    }

    public enum Phase: Hashable, Sendable {
        // The app isn't in front.
        case paused
        case connecting
        case live
        // Until the next try.
        case waiting
        case ended(Ending)
    }

    public struct Timing: Sendable {
        // Between tries, twice as long each time.
        public var firstDelay = Duration.milliseconds(500)
        public var longestDelay = Duration.seconds(10)
        // After a key frame was asked for and didn't come.
        public var keyFrameWait = 1.0

        public init() {}
    }

    // At most what this screen shows of a display, in pixels.
    public struct Size: Hashable, Sendable {
        public var width: Int
        public var height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    public private(set) var phase = Phase.paused
    // The Mac hasn't answered for a few seconds, so what is on the screen is old.
    public private(set) var isStalled = false
    // There is a picture on the screen, also an old one.
    public private(set) var hasPicture = false
    // Of the Status message: 0 while there is a picture.
    public private(set) var noPicture: UInt8 = 0
    public private(set) var displays: [ScreenDisplay] = []
    public private(set) var displayID: UInt8?
    public private(set) var pointer = ScreenPointer()
    // The person's last input may not have reached the machine. Until the person saw that.
    public var didLoseInput = false

    private var hostTakesInput = false
    // Between giving control back and the Mac's word for it.
    public private(set) var isInputStopped = false
    public private(set) var hasSound = false

    @ObservationIgnored public let renderer: any ScreenRendering
    @ObservationIgnored private let sound: any SoundPlaying
    @ObservationIgnored private let open: @Sendable () async throws(OpenFailure) -> any ScreenChannel
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private let connectionTiming: ScreenConnection.Timing
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var connection: ScreenConnection?
    @ObservationIgnored private var size: Size?
    @ObservationIgnored private var frameRate: UInt8 = 60
    @ObservationIgnored private var sentView: ViewRequest?
    @ObservationIgnored private var keyFrameAsked: Double?
    @ObservationIgnored private var pointerImages: [UInt8: PointerImage] = [:]
    @ObservationIgnored private var pointerMoved = 0.0
    @ObservationIgnored private var buttons: PointerButtons = []
    @ObservationIgnored private var keys: [UInt16] = []

    public convenience init(
        renderer: any ScreenRendering, sound: any SoundPlaying,
        open: @escaping @Sendable () async throws(OpenFailure) -> any ScreenChannel
    ) {
        self.init(
            renderer: renderer, sound: sound, clock: ContinuousClock(), timing: Timing(),
            connectionTiming: ScreenConnection.Timing(), open: open)
    }

    init(
        renderer: any ScreenRendering, sound: any SoundPlaying, clock: any Clock<Duration>, timing: Timing,
        connectionTiming: ScreenConnection.Timing,
        open: @escaping @Sendable () async throws(OpenFailure) -> any ScreenChannel
    ) {
        self.renderer = renderer
        self.sound = sound
        self.open = open
        self.clock = clock
        self.timing = timing
        self.connectionTiming = connectionTiming
    }

    isolated deinit {
        run?.cancel()
        connection?.close()
        sound.stop()
    }

    public var display: ScreenDisplay? { displays.first { $0.id == displayID } }

    public var hasControl: Bool { phase == .live && hostTakesInput && !isInputStopped }
    // What the person does reaches the machine now.
    public var takesInput: Bool { hasControl && !isStalled }

    // MARK: - Life

    // Opens the view, or opens it anew.
    public func start() {
        replaceRun { [weak self] in await self?.keepOpen() }
    }

    // The app leaves the screen. The last picture stays.
    public func pause() {
        replaceRun(nil)
        phase = .paused
    }

    // What kept the view from opening may be over.
    public func retry() {
        switch phase {
        case .waiting: start()
        case .paused, .connecting, .live, .ended: break
        }
    }

    private func replaceRun(_ body: (@Sendable () async -> Void)?) {
        let old = run
        old?.cancel()
        disconnect()
        run = body.map { body in
            Task {
                await old?.value
                guard !Task.isCancelled else { return }
                await body()
            }
        }
    }

    private func disconnect() {
        connection?.close()
        connection = nil
        isStalled = false
        hostTakesInput = false
        isInputStopped = false
        sentView = nil
        keyFrameAsked = nil
        pointerImages = [:]
        buttons = []
        keys = []
        sound.stop()
    }

    private func keepOpen() async {
        var delay = timing.firstDelay
        while !Task.isCancelled {
            phase = .connecting
            do throws(OpenFailure) {
                let channel = try await open()
                guard !Task.isCancelled else { return channel.close(.done) }
                let (code, wasLive) = await follow(channel)
                guard !Task.isCancelled else { return }
                disconnect()
                if wasLive { delay = timing.firstDelay }
                if let ending = code.flatMap(Ending.init) {
                    phase = .ended(ending)
                    return
                }
            } catch {
                guard !Task.isCancelled else { return }
                if error == .final {
                    phase = .ended(.notOpened)
                    return
                }
            }
            phase = .waiting
            guard (try? await clock.sleep(for: delay)) != nil else { return }
            delay = min(delay * 2, timing.longestDelay)
        }
    }

    // Until the channel ends.
    private func follow(_ channel: any ScreenChannel) async -> (ScreenClose?, wasLive: Bool) {
        let connection = ScreenConnection(channel, timing: connectionTiming)
        self.connection = connection
        let reading = Task { await connection.run() }
        defer { reading.cancel() }
        for await event in connection.events {
            guard !Task.isCancelled else { break }
            switch event {
            case .message(let message, let arrival): take(message, at: arrival, from: connection)
            case .stalled(let lostInputs):
                isStalled = true
                if lostInputs > 0 { didLoseInput = true }
                // The connection lets go of it once the Mac answers.
                forgetHeld()
            case .resumed: isStalled = false
            case .ended(let code, let lostInputs):
                if lostInputs > 0 { didLoseInput = true }
                return (code, phase == .live)
            }
        }
        return (nil, phase == .live)
    }

    // MARK: - From the Mac

    private func take(_ message: HostMessage, at arrival: Double, from connection: ScreenConnection) {
        switch message {
        case .displays(let displays):
            self.displays = displays
            if display == nil {
                displayID = (displays.first(where: \.isPrimary) ?? displays.first)?.id
                centerPointer()
            }
            if let display { pointer.place = ScreenPointer.clamped(pointer.place, to: display) }
            phase = .live
            sendView()
        case .configuration(let configuration):
            if configuration.display == displayID { renderer.configure(configuration) }
        case .frame(let frame): show(frame, arrival, connection)
        case .pointerImage(let image): pointerImages[image.slot] = image
        case .pointer(let display, let slot, let x, let y): movePointer(on: display, slot, x, y)
        case .sound(_, let packet): if hasSound { sound.play(packet) }
        case .status(let picture, let takesInput):
            noPicture = picture
            hostTakesInput = takesInput
            if !takesInput {
                isInputStopped = false
                forgetHeld()
            }
        case .inputDone, .mark, .clipboardChanged, .clipboard: break
        }
    }

    private func show(_ frame: VideoFrame, _ arrival: Double, _ connection: ScreenConnection) {
        // One sent before the Mac knew of another display.
        guard frame.display == displayID else {
            return connection.send(
                .frameDone(display: frame.display, sequence: frame.sequence, isShown: false, heldMicroseconds: 0))
        }
        let isShown = renderer.show(frame)
        let now = ScreenClock.seconds
        connection.send(
            .frameDone(
                display: frame.display, sequence: frame.sequence, isShown: isShown,
                heldMicroseconds: UInt32(clamping: Int(max(0, now - arrival) * 1_000_000))))
        if isShown {
            keyFrameAsked = nil
            if !hasPicture { hasPicture = true }
        } else if keyFrameAsked.map({ now - $0 > timing.keyFrameWait }) ?? true {
            keyFrameAsked = now
            connection.send(.keyFrame(display: frame.display))
        }
    }

    private func movePointer(on displayID: UInt8, _ slot: UInt8, _ x: UInt16, _ y: UInt16) {
        guard displayID == self.displayID, let display else { return }
        pointer.look =
            switch slot {
            case ScreenWire.hiddenPointer: .hidden
            case ScreenWire.pointerInPicture: .inPicture
            default: pointerImages[slot].map { .image($0) } ?? pointer.look
            }
        // While the person moves it, the Mac's word is older than the hand.
        guard ScreenClock.seconds - pointerMoved > 0.5 else { return }
        pointer.place = CGPoint(
            x: ScreenWire.pixel(at: x, side: Int(display.width)), y: ScreenWire.pixel(at: y, side: Int(display.height)))
    }

    // Until the Mac says where it is.
    private func centerPointer() {
        guard let display else { return }
        pointer.place = CGPoint(x: Int(display.width) / 2, y: Int(display.height) / 2)
    }

    // MARK: - What the person looks at

    public func setSize(_ size: Size, framesPerSecond: Int) {
        self.size = size
        frameRate = UInt8(clamping: max(1, framesPerSecond))
        sendView()
    }

    public func show(display id: UInt8) {
        guard id != displayID, displays.contains(where: { $0.id == id }) else { return }
        letGo()
        displayID = id
        centerPointer()
        hasPicture = false
        renderer.clear()
        sendView()
    }

    public func setSound(_ isOn: Bool) {
        hasSound = isOn
        if !isOn { sound.stop() }
        sendView()
    }

    private func sendView() {
        guard let connection, let display, let size else { return }
        let view = ViewRequest(
            codecs: [.h264, .hevc], frameRate: frameRate, wantsSound: hasSound,
            displays: [
                .init(
                    id: display.id, width: UInt16(clamping: max(1, size.width)),
                    height: UInt16(clamping: max(1, size.height)))
            ])
        guard view != sentView else { return }
        sentView = view
        connection.send(.view(view))
    }

    // MARK: - What the person does

    // From now on nothing goes to the machine, until the Mac takes input anew or `resumeInput()`.
    public func stopInput() {
        isInputStopped = true
        connection?.stopInput()
        forgetHeld()
    }

    // The person kept control after all.
    public func resumeInput() {
        guard isInputStopped else { return }
        isInputStopped = false
        connection?.resumeInput()
    }

    @discardableResult
    private func send(_ input: ScreenInput, at time: Double) -> Bool {
        guard takesInput, let connection else { return false }
        return connection.send(input, madeAt: time)
    }

    // `place` is in the display's pixels.
    public func movePointer(to place: CGPoint, at time: Double = ScreenClock.seconds) {
        guard takesInput, let display else { return }
        pointer.place = ScreenPointer.clamped(place, to: display)
        pointerMoved = ScreenClock.seconds
        sendPointer(at: time)
    }

    public func movePointer(by step: CGVector, at time: Double = ScreenClock.seconds) {
        movePointer(to: CGPoint(x: pointer.place.x + step.dx, y: pointer.place.y + step.dy), at: time)
    }

    public func setButtons(_ buttons: PointerButtons, at time: Double = ScreenClock.seconds) {
        guard takesInput, buttons != self.buttons else { return }
        self.buttons = buttons
        sendPointer(at: time)
    }

    public func click(_ button: PointerButtons, at time: Double = ScreenClock.seconds) {
        setButtons(buttons.union(button), at: time)
        setButtons(buttons.subtracting(button), at: time)
    }

    private func sendPointer(at time: Double) {
        guard let display else { return }
        let (x, y) = (Int(pointer.place.x), Int(pointer.place.y))
        send(
            .pointer(
                display: display.id, buttons: buttons, x: ScreenWire.place(ofPixel: x, side: Int(display.width)),
                y: ScreenWire.place(ofPixel: y, side: Int(display.height))), at: time)
    }

    // In 1/120 of a notch, positive down and right.
    public func scroll(dx: Int, dy: Int, at time: Double = ScreenClock.seconds) {
        guard dx != 0 || dy != 0 else { return }
        send(.scroll(dx: Int16(clamping: dx), dy: Int16(clamping: dy)), at: time)
    }

    public func key(_ usage: UInt16, isDown: Bool, at time: Double = ScreenClock.seconds) {
        guard ScreenWire.keyUsages.contains(usage), isDown != keys.contains(usage),
            send(.key(usage: usage, isDown: isDown), at: time)
        else { return }
        if isDown { keys.append(usage) } else { keys.removeAll { $0 == usage } }
    }

    // Pressed in this order and let go in the other.
    public func press(_ usages: [UInt16], at time: Double = ScreenClock.seconds) {
        let new = usages.filter { !keys.contains($0) }
        for usage in new { key(usage, isDown: true, at: time) }
        for usage in new.reversed() { key(usage, isDown: false, at: time) }
    }

    public func type(_ inputs: [ScreenInput], at time: Double = ScreenClock.seconds) {
        for input in inputs { send(input, at: time) }
    }

    // Every key and button up, as when the app loses the keyboard in the middle of a shortcut.
    public func letGo() {
        for usage in keys.reversed() { key(usage, isDown: false) }
        setButtons([])
        forgetHeld()
    }

    private func forgetHeld() {
        keys = []
        buttons = []
    }
}

extension ScreenViewer.Ending {
    // Nil for an end after which another try can help.
    fileprivate init?(_ code: ScreenClose) {
        switch code {
        case .machineStopped: self = .machineStopped
        case .deviceRemoved: self = .deviceRemoved
        case .tooManyViewers: self = .tooManyViewers
        case .malformed: self = .malformed
        case .done, .goingAway, .silent, .inputTooLate: return nil
        }
    }
}
