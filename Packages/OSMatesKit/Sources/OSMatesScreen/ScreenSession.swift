import Dispatch
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesScreenWire
import OSMatesVideo
import Synchronization

// The screens' side of the runner in the worker, over the canvases its machine's views share.
public struct ScreenHost: ScreenHosting {
    public init() {}

    public func open(
        _ view: UUID, source: any ViewSource, sound: (any MachineSoundFeed)?, channel: any ViewChannel,
        machine: any ScreenMachine
    ) async throws -> any MachineScreen {
        guard let source = source as? any CanvasSource else {
            throw ServiceError.controlFailed("This machine's picture has no canvas to share.")
        }
        let session = ScreenSession(view, source: source, sound: sound, channel: channel, machine: machine)
        await session.start()
        return session
    }
}

// One viewer's screens, sound and input for one machine, over the socket to the process that has its WebSocket
// (docs/remote-protocol.md section 5.1).
actor ScreenSession: MachineScreen {
    private static let checkInterval = Duration.milliseconds(500)
    private static let display: UInt8 = 0

    // Input never waits for a thread of the cooperative pool.
    private let queue = DispatchSerialQueue(label: "com.osmates.screen-session", qos: .userInteractive)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    nonisolated let gate: ViewInputGate
    private let view: UUID
    private let source: any CanvasSource
    private let feed: (any MachineSoundFeed)?
    private let channel: any ViewChannel
    private let writer: LinkWriter
    private weak var machine: (any ScreenMachine)?
    private let makeEncoder: PictureSender.MakeEncoder

    private var started = 0.0
    private var isStarted = false
    private var state = ScreenState(displays: [], takesInput: false)
    private var displays: [ScreenDisplay] = []
    private var inputs = ScreenInputs(displays: [], takesInput: false)
    private var steps = InputSteps()
    private var releases: [ScreenInput] = []
    private var isDelivering = false
    private var saidDone: UInt32 = 0
    private var noPicture: NoPicture?
    private var readsStarted: UInt64 = 0
    private var readTaken: UInt64 = 0
    private var pictures: PictureSender?
    private var detach: (@Sendable () async -> Void)?
    private var sound: SoundSender?
    private var tasks: [Task<Void, Never>] = []
    private var didEnd = false

    init(
        _ view: UUID, source: any CanvasSource, sound: (any MachineSoundFeed)?, channel: any ViewChannel,
        machine: any ScreenMachine, encoder: @escaping PictureSender.MakeEncoder = PictureSender.hardwareEncoder
    ) {
        (self.view, self.source, self.channel, self.machine) = (view, source, channel, machine)
        feed = sound
        makeEncoder = encoder
        writer = LinkWriter(channel)
        gate = ViewInputGate(hasLeft: { [channel] in channel.isClosed })
    }

    func start() {
        let messages = channel.messages
        tasks.append(
            Task { [weak self] in
                for await data in messages { await self?.take(data) }
                await self?.end(.closed)
            })
    }

    // MARK: - From the runner

    func machineChanged() async {
        guard isStarted else { return }
        _ = await readMachine()
        deliver()
    }

    func end(_ end: RemoteViewEnd) async {
        guard !didEnd else { return }
        didEnd = true
        gate.close()
        writer.end(end.close)
        for task in tasks { task.cancel() }
        sound?.end()
        sound = nil
        let detach = detach
        self.detach = nil
        await machine?.screenEnded(view, end)
        await detach?()
    }

    // MARK: - From the process with the WebSocket

    private func take(_ data: Data) async {
        // What came before the other end closed doesn't count after it.
        guard !didEnd, gate.isOpen else { return }
        guard let link = try? ScreenLink.decode(data) else { return await end(.malformed) }
        switch link {
        case .opened where !isStarted: await opened()
        case .received(let message, let nanoseconds) where isStarted:
            send(.read(UInt32(message.count)))
            await received(message, at: nanoseconds)
        case .roundTrip(let nanoseconds) where isStarted:
            pictures?.tell(.roundTrip(Double(nanoseconds) / 1e9))
        default: await end(.malformed)
        }
    }

    // Marks and times start here: a mark that waited for the handshake would make all input look older.
    private func opened() async {
        started = ScreenClock.seconds
        guard await readMachine(saysIt: false) != nil, !didEnd else { return }
        inputs = ScreenInputs(displays: displays, takesInput: state.takesInput)
        send(.displays(displays))
        // Without it the viewer shows one of its own.
        if state.showsPointer {
            send(.pointer(display: Self.display, slot: ScreenWire.pointerInPicture, x: 0, y: 0))
        }
        sayStatus()
        sendMark()
        isStarted = true
        let (started, makeEncoder) = (started, makeEncoder)
        let made = Mutex<PictureSender?>(nil)
        let detach = await source.attach(view) { canvas, freed in
            let pictures = PictureSender(
                display: Self.display, started: started, canvas: canvas, encoder: makeEncoder, freed: freed
            ) { [weak self] outputs in await self?.show(outputs) }
            made.withLock { $0 = pictures }
            return pictures
        }
        guard !didEnd else { return await detach() }
        (self.detach, pictures) = (detach, made.withLock { $0 })
        tasks.append(every(ScreenWire.markInterval) { $0.sendMark() })
        tasks.append(every(Self.checkInterval) { await $0.check() })
        await machine?.screenOpened(view)
    }

    private func every(
        _ interval: Duration, _ body: @escaping @Sendable (isolated ScreenSession) async -> Void
    ) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                await body(self)
            }
        }
    }

    private func received(_ data: Data, at nanoseconds: UInt64) async {
        do {
            // A type of a later version is nil.
            guard let message = try ViewerMessage.decode(data) else { return }
            try await take(message, bytes: data.count, at: nanoseconds)
        } catch {
            await end(error as? ScreenInputEnd == .tooLate ? .inputStalled : .malformed)
        }
    }

    private func take(_ message: ViewerMessage, bytes: Int, at nanoseconds: UInt64) async throws {
        switch message {
        case .view(let view):
            letGo(inputs.setViewed(!view.displays.isEmpty))
            pictures?.tell(.view(view))
            listen(view.wantsSound && !view.displays.isEmpty)
        case .frameDone(let display, let sequence, let isShown, let held):
            inputs.frameDone(sequence, of: display, isShown: isShown)
            pictures?.tell(
                .done(display: display, sequence: sequence, held: Double(held) / 1e6, at: Self.seconds(at: nanoseconds))
            )
        case .keyFrame(let display):
            if display == Self.display { pictures?.tell(.keyFrame) }
        case .markSeen(let number, let time): try inputs.markSeen(number, viewerTime: time)
        case .input(let time, let input):
            try inputs.receive(input, time: time, bytes: bytes, at: Int64(nanoseconds / 1_000_000))
            deliver()
        // The machine's clipboard goes over this socket once the clipboard operations are there.
        case .setClipboard, .getClipboard: break
        }
    }

    // The pictures' clock stops while the Mac sleeps, the messages' doesn't.
    private static func seconds(at nanoseconds: UInt64) -> Double {
        let now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        return ScreenClock.seconds - Double(now > nanoseconds ? now - nanoseconds : 0) / 1e9
    }

    // MARK: - To the viewer

    private func send(_ message: HostMessage) {
        guard let data = try? message.encoded() else { return }
        send(.send(data))
    }

    private func send(_ link: ScreenLink) {
        guard !didEnd, !writer.send(link) else { return }
        Task { await self.end(.inputOverflow) }
    }

    private func sayStatus() { send(.status(picture: noPicture?.rawValue ?? 0, takesInput: inputs.takesInput)) }

    private func sendMark() { send(.mark(inputs.mark(at: ScreenClock.milliseconds))) }

    private func show(_ outputs: [PictureSender.Output]) async {
        guard !didEnd else { return }
        for output in outputs {
            switch output {
            case .picture(let reason):
                noPicture = reason
                sayStatus()
            case .configuration(let made): send(.configuration(made))
            case .frame(let frame, let size):
                inputs.sentFrame(frame.sequence, of: frame.display, size: size)
                send(.frame(frame))
            case .broken: await end(.malformed)
            }
        }
    }

    private func listen(_ wants: Bool) {
        guard wants != (sound != nil), let feed else { return }
        sound?.end()
        sound =
            wants
            ? SoundSender(feed, started: started) { [writer] microseconds, packet in
                // Late sound helps nobody, and a gap in it is small.
                guard !writer.isBehind,
                    let data = try? HostMessage.sound(microseconds: microseconds, packet: packet).encoded()
                else { return }
                _ = writer.send(.send(data))
            } : nil
    }

    // MARK: - The machine

    // The state as it is now. An answer older than one already used changes nothing.
    private func readMachine(saysIt: Bool = true) async -> ScreenState? {
        readsStarted += 1
        let read = readsStarted
        guard let now = await machine?.screenState(), !didEnd else { return nil }
        guard read > readTaken else { return state }
        readTaken = read
        state = now
        let steady = now.displays.map {
            ScreenDisplay(
                id: UInt8(clamping: $0.index), isPrimary: $0.index == 0, width: UInt16(clamping: max(1, $0.width)),
                height: UInt16(clamping: max(1, $0.height)))
        }
        let changing = Set(now.displays.filter(\.isResizing).map { UInt8(clamping: $0.index) })
        inputs.change(steady, changing: changing)
        if steady != displays, changing.isEmpty {
            displays = steady
            if saysIt { send(.displays(steady)) }
        }
        if saysIt, now.takesInput != inputs.takesInput {
            letGo(inputs.setTakesInput(now.takesInput, at: ScreenClock.milliseconds))
            sayStatus()
        }
        return now
    }

    private func check() async {
        _ = await readMachine()
        do { try inputs.check(at: ScreenClock.milliseconds) } catch {
            return await end(error == .tooLate ? .inputStalled : .malformed)
        }
        deliver()
    }

    private func letGo(_ inputs: [ScreenInput]) {
        releases += inputs
        deliver()
    }

    // One input at a time, in order; the next once the machine took the one before.
    private func deliver() {
        guard !isDelivering, !didEnd, !(inputs.isEmpty && releases.isEmpty) else { return }
        isDelivering = true
        Task {
            do {
                while !didEnd, try await deliverNext() {}
                isDelivering = false
                deliver()
            } catch {
                await end(error as? ScreenInputEnd == .malformed ? .malformed : .inputStalled)
            }
        }
    }

    // False once nothing waits.
    private func deliverNext() async throws -> Bool {
        let now = ScreenClock.milliseconds
        if !releases.isEmpty {
            try await give(releases.removeFirst(), before: now + InputClock.oldestWhenTaken)
            return true
        }
        guard !inputs.isEmpty else { return false }
        _ = await readMachine()
        guard !didEnd, releases.isEmpty else { return true }
        let next = try inputs.next(at: ScreenClock.milliseconds)
        if let next {
            try await give(next.input, before: next.deadline)
            inputs.taken()
        }
        sayDone()
        return next != nil
    }

    private func give(_ input: ScreenInput, before deadline: Int64) async throws {
        let left = Duration.milliseconds(deadline - ScreenClock.milliseconds)
        let deadline = gate.deadline(at: .now + left)
        for step in steps.steps(for: input, on: state) {
            guard let machine, !didEnd else { return }
            guard await machine.take(step, of: view, before: deadline) else { throw ScreenInputEnd.tooLate }
        }
    }

    private func sayDone() {
        guard inputs.doneThrough != saidDone else { return }
        saidDone = inputs.doneThrough
        send(.inputDone(through: saidDone))
    }
}

extension RemoteViewEnd {
    var close: ScreenClose {
        switch self {
        case .closed: .done
        case .machineStopped: .machineStopped
        case .inputOverflow, .malformed: .malformed
        case .inputStalled: .inputTooLate
        case .notAllowed: .deviceRemoved
        }
    }
}
