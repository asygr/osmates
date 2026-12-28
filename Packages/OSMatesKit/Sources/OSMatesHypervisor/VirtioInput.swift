import Foundation
import OSMatesDomain

// VIRTIO 1.3, 5.8, whose section numbers these are: one of Linux's input devices over a virtio function (ADR-0295). A
// subclass says what it has and what changed since the last events, so that whatever the guest was too slow to read it
// still ends up with the state the host has. An update waits whole and reaches the guest as its buffers come (5.8.6.2).
class VirtioInput: VirtioPCIFunction, StatefulDevice, @unchecked Sendable {
    static let queueSize: UInt16 = 64
    // Events a guest that reads none leaves waiting; past it only the newest state counts.
    static let backlogLimit = 512

    enum Queue {
        static let event = 0
        static let status = 1
    }

    // virtio_input_config_select (5.8.4).
    enum Selection {
        static let name: UInt8 = 0x01
        static let serial: UInt8 = 0x02
        static let identifiers: UInt8 = 0x03
        static let properties: UInt8 = 0x10
        static let events: UInt8 = 0x11
        static let axis: UInt8 = 0x12
    }

    struct Description {
        var name: String
        var serial: String
        var identifier: USBDeviceID
        var properties: [UInt16] = []
        // The codes of each event type the device has.
        var codes: [UInt16: [UInt16]]
    }

    // virtio_input_absinfo without the fuzz, the flat and the resolution, which are 0.
    struct Axis: Equatable {
        var minimum: Int32 = 0
        var maximum: Int32
    }

    // BUS_VIRTUAL.
    private static let bus: UInt16 = 0x06
    private static let payloadLimit = 128

    let description: Description
    private let name: String
    private var select: UInt8 = 0
    private var subselect: UInt8 = 0
    private var buffers: [Virtqueue.Chain] = []
    private var waiting: [LinuxInputEvent] = []

    init(
        memory: GuestMemory, classCode: UInt32, description: Description, powerManaged: Bool,
        interruptLine: @escaping @Sendable (Bool) -> Void, sendMessage: @escaping @Sendable (UInt64, UInt32) -> Void
    ) {
        self.description = description
        name = "the virtio input device \(description.name)"
        super.init(
            memory: memory, deviceType: 18, classCode: classCode, features: 0,
            queueSizes: [Self.queueSize, Self.queueSize], powerManaged: powerManaged, interruptLine: interruptLine,
            sendMessage: sendMessage)
    }

    // MARK: - Subclass hooks, with `deviceLock` held

    // The events that take the guest from what it was told to the state now, without the report that ends them; the
    // state now then counts as told.
    func takeChanges() -> [LinuxInputEvent] { [] }
    func axis(_ code: UInt16) -> Axis? { nil }
    func take(status event: LinuxInputEvent) {}
    func forgetState() {}
    func capturedContents() -> Contents { preconditionFailure("each input device has its own") }
    func restore(contents: Contents) throws {}

    // Whether the guest has events to read.
    var backlog: Int {
        deviceLock.withLock { waiting.count }
    }

    // MARK: - Configuration (5.8.4, 5.8.5)

    override func readDeviceSpecific(at offset: UInt64, width: Int) -> UInt64 {
        let payload = payload()
        return Self.read(
            [select, subselect, UInt8(payload.count), 0, 0, 0, 0, 0] + payload, at: offset, width: width)
    }

    override func writeDeviceSpecific(_ value: UInt64, at offset: UInt64, width: Int) {
        for index in 0..<width {
            let byte = UInt8(truncatingIfNeeded: value >> (8 * UInt64(index)))
            switch offset + UInt64(index) {
            case 0: select = byte
            case 1: subselect = byte
            default: break
            }
        }
    }

    // Empty for what the device doesn't have, whose size is then 0 (5.8.5.2).
    private func payload() -> [UInt8] {
        let identifies = subselect == 0
        switch select {
        case Selection.name where identifies:
            return Array(description.name.utf8.prefix(Self.payloadLimit))
        case Selection.serial where identifies:
            return Array(description.serial.utf8.prefix(Self.payloadLimit))
        case Selection.identifiers where identifies:
            return [Self.bus, description.identifier.vendor, description.identifier.product, 1].flatMap(AML.bytes)
        case Selection.properties where identifies:
            return Self.bitmap(description.properties)
        case Selection.events:
            return Self.bitmap(description.codes[UInt16(subselect)] ?? [])
        case Selection.axis:
            guard let axis = axis(UInt16(subselect)) else { return [] }
            return AML.bytes(UInt32(bitPattern: axis.minimum)) + AML.bytes(UInt32(bitPattern: axis.maximum))
                + [UInt8](repeating: 0, count: 12)
        default:
            return []
        }
    }

    static func bitmap(_ codes: [UInt16]) -> [UInt8] {
        guard let last = codes.max() else { return [] }
        var bytes = [UInt8](repeating: 0, count: Int(last) / 8 + 1)
        for code in codes {
            bytes[Int(code) / 8] |= 1 << (code % 8)
        }
        return bytes
    }

    // MARK: - Queues

    override func process(queue index: Int) {
        switch index {
        case Queue.event: takeBuffers()
        case Queue.status: takeStatus()
        default: break
        }
    }

    override func driverReady() {
        takeBuffers()
        takeStatus()
    }

    override func resetDeviceSpecific() {
        select = 0
        subselect = 0
        buffers = []
        waiting = []
        forgetState()
    }

    // With `deviceLock` held: what changed goes to the guest, or waits for its buffers.
    func follow() {
        guard isDriverReady, !isQuiesced else { return }
        if waiting.count < Self.backlogLimit {
            let changes = takeChanges()
            if !changes.isEmpty {
                waiting += changes + [.report]
            }
        }
        deliver()
    }

    private func takeBuffers() {
        guard isDriverReady, !isQuiesced else { return }
        do {
            buffers += try queues[Queue.event].takeAvailable(from: memory)
        } catch {
            needsReset()
            return
        }
        follow()
    }

    // One event a buffer (5.8.6.1); one too short for it goes back empty.
    private func deliver() {
        var used: [(chain: Virtqueue.Chain, written: Int)] = []
        while let event = waiting.first, let chain = buffers.first {
            buffers.removeFirst()
            guard chain.writableLength >= LinuxInputEvent.size else {
                used.append((chain: chain, written: 0))
                continue
            }
            waiting.removeFirst()
            used.append((chain: chain, written: Virtqueue.write(Data(event.bytes), into: chain, of: memory)))
        }
        complete(used, on: Queue.event)
    }

    private func takeStatus() {
        guard isDriverReady, !isQuiesced else { return }
        let chains: [Virtqueue.Chain]
        do {
            chains = try queues[Queue.status].takeAvailable(from: memory)
        } catch {
            needsReset()
            return
        }
        for chain in chains {
            if let event = LinuxInputEvent(Virtqueue.read(chain, from: memory, limit: LinuxInputEvent.size)) {
                take(status: event)
            }
        }
        complete(chains.map { (chain: $0, written: 0) }, on: Queue.status)
    }

    // MARK: - Saved state (ADR-0064)

    enum Contents: Codable, Equatable, Sendable {
        case touchscreen(VirtioTouchscreen.SavedTouches)
        case keyboard(VirtioKeyboard.SavedKeys)
    }

    struct SavedState: Codable, Equatable, Sendable {
        var transport: TransportState
        var select: UInt8
        var subselect: UInt8
        var eventHeads: [UInt16]
        // Whole events, as the guest reads them.
        var waiting: [UInt8]
        var contents: Contents
    }

    func quiesce() {
        quiesceTransport()
    }

    func resume() {
        resumeTransport()
        deviceLock.withLock {
            takeBuffers()
            takeStatus()
        }
    }

    func capture() -> DeviceState {
        deviceLock.withLock {
            .input(
                SavedState(
                    transport: capturedTransport(), select: select, subselect: subselect,
                    eventHeads: buffers.map(\.head), waiting: waiting.flatMap(\.bytes), contents: capturedContents()))
        }
    }

    // The guest holds what it was told, and this host nothing: resuming lets it all go.
    func restore(_ saved: DeviceState) throws {
        guard case .input(let saved) = saved else { throw DeviceState.mismatch(name, saved) }
        try deviceLock.withLock {
            try restoreTransport(saved.transport, device: name)
            // An update joins the backlog whole, so the last one may pass the limit.
            let mostWaiting = (Self.backlogLimit + VirtioTouchscreen.largestUpdate) * LinuxInputEvent.size
            guard saved.eventHeads.count <= Int(queues[Queue.event].size), saved.waiting.count <= mostWaiting,
                saved.waiting.count % LinuxInputEvent.size == 0
            else { throw DeviceState.invalid(name, "holds more buffers than its queue or too many events") }
            do {
                buffers = try saved.eventHeads.map { try queues[Queue.event].heldChain(from: $0, in: memory) }
            } catch {
                throw DeviceState.invalid(name, "holds a buffer its ring does not describe")
            }
            waiting = stride(from: 0, to: saved.waiting.count, by: LinuxInputEvent.size).compactMap {
                LinuxInputEvent(saved.waiting[$0..<$0 + LinuxInputEvent.size])
            }
            select = saved.select
            subselect = saved.subselect
            try restore(contents: saved.contents)
        }
    }

    func mismatch() -> HypervisorError {
        DeviceState.invalid(name, "was given another input device's state")
    }

    func invalid(_ problem: String) -> HypervisorError {
        DeviceState.invalid(name, problem)
    }
}
