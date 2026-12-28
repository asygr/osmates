import Foundation

// VIRTIO 1.3, 5.3, whose section numbers these are. With one port it has none of the device's features, and Linux names
// it hvc0: set-up scripts, installers' gettys and console sign-ins use it as on Virtualization.framework; the kernel's
// own console stays the PL011 (ADR-0223). With more, each port is a console, which Linux names hvc0 on in order.
final class VirtioConsole: VirtioPCIFunction, StatefulDevice, @unchecked Sendable {
    typealias Output = @Sendable (UnsafeRawBufferPointer) -> Void

    static let queueSize: UInt16 = 128
    // VIRTIO_CONSOLE_F_MULTIPORT (5.3.3).
    static let multiport: UInt64 = 1 << 1
    // A vector for each queue: two of each port, the control queues, and the configuration's.
    static let portLimit = 30
    // As the PL011's: nothing sends megabytes of it.
    static let inputLimit = 1 << 20
    // Linux writes a page or less at a time; a longer chain's rest is dropped, not copied.
    static let largestWrite = 64 << 10
    // More than a driver that takes them as it asks ever leaves waiting.
    static let messageLimit = 8 * portLimit

    // 5.3.2.
    enum Queue {
        static let receive = 0
        static let transmit = 1
        static let controlReceive = 2
        static let controlTransmit = 3

        static func receive(ofPort port: Int) -> Int { port == 0 ? receive : 2 * port + 2 }
        static func transmit(ofPort port: Int) -> Int { port == 0 ? transmit : 2 * port + 3 }
    }

    // struct virtio_console_control (5.3.6.2).
    struct Message: Codable, Equatable, Sendable {
        enum Event {
            static let deviceReady: UInt16 = 0
            static let portAdd: UInt16 = 1
            static let portReady: UInt16 = 3
            static let consolePort: UInt16 = 4
            static let portOpen: UInt16 = 6
        }

        static let size = 8

        var port: UInt32
        var event: UInt16
        var value: UInt16

        init(port: UInt32, event: UInt16, value: UInt16) {
            (self.port, self.event, self.value) = (port, event, value)
        }

        init?(_ bytes: Data) {
            guard bytes.count >= Self.size else { return nil }
            (port, event, value) = bytes.withUnsafeBytes {
                (
                    UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)),
                    UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt16.self)),
                    UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: 6, as: UInt16.self))
                )
            }
        }

        var bytes: Data { Data(AML.bytes(port) + AML.bytes(event) + AML.bytes(value)) }
    }

    private struct Port {
        // On the vCPU thread that notified, with `deviceLock` held: Linux's hvc console spins until each write comes
        // back.
        let output: Output
        var receiveBuffers: [Virtqueue.Chain] = []
        // What the host sent and no receive buffer has taken yet.
        var input: [UInt8] = []
    }

    private var ports: [Port]
    private var controlBuffers: [Virtqueue.Chain] = []
    // Control messages no buffer has taken yet.
    private var messages: [Message] = []

    init(
        memory: GuestMemory, powerManaged: Bool = false, ports outputs: [Output],
        interruptLine: @escaping @Sendable (Bool) -> Void, sendMessage: @escaping @Sendable (UInt64, UInt32) -> Void
    ) {
        precondition((1...Self.portLimit).contains(outputs.count))
        ports = outputs.map { Port(output: $0) }
        let queues = outputs.count == 1 ? 2 : 2 * outputs.count + 2
        super.init(
            memory: memory, deviceType: 3, classCode: 0x07_8000, features: outputs.count == 1 ? 0 : Self.multiport,
            queueSizes: [UInt16](repeating: Self.queueSize, count: queues), powerManaged: powerManaged,
            interruptLine: interruptLine, sendMessage: sendMessage)
    }

    convenience init(
        memory: GuestMemory, powerManaged: Bool = false, output: @escaping Output,
        interruptLine: @escaping @Sendable (Bool) -> Void, sendMessage: @escaping @Sendable (UInt64, UInt32) -> Void
    ) {
        self.init(
            memory: memory, powerManaged: powerManaged, ports: [output], interruptLine: interruptLine,
            sendMessage: sendMessage)
    }

    // Takes what fits under the limit; the driver gets it as it posts receive buffers.
    func receive(_ bytes: Data, onPort port: Int = 0) {
        deviceLock.withLock {
            guard ports.indices.contains(port) else { return }
            ports[port].input.append(contentsOf: bytes.prefix(max(0, Self.inputLimit - ports[port].input.count)))
            deliver(toPort: port)
        }
    }

    // Dropped while the driver has not taken what came before, as when the machine is paused.
    func offer(_ bytes: Data, onPort port: Int) {
        deviceLock.withLock {
            guard ports.indices.contains(port), isDriverReady, ports[port].input.isEmpty else { return }
            ports[port].input = Array(bytes)
            deliver(toPort: port)
        }
    }

    // U-Boot's driver asks for the ports, and waits for the answers, before it sets DRIVER_OK.
    override var servesBeforeDriverOK: Bool { ports.count > 1 }

    // The columns, the rows and max_nr_ports (5.3.4).
    override func readDeviceSpecific(at offset: UInt64, width: Int) -> UInt64 {
        Self.read(AML.bytes(UInt32(0)) + AML.bytes(UInt32(ports.count)), at: offset, width: width)
    }

    // MARK: - Queues

    // Ports past the first are the driver's only with the feature.
    private var usablePorts: Range<Int> {
        negotiatedFeatures & Self.multiport != 0 ? ports.indices : 0..<1
    }

    override func process(queue index: Int) {
        if index == Queue.controlReceive || index == Queue.controlTransmit {
            return control()
        }
        let port = index < Queue.controlReceive ? 0 : index / 2 - 1
        guard usablePorts.contains(port) else { return }
        if index % 2 == 0 {
            takeReceiveBuffers(ofPort: port)
        } else {
            transmit(fromPort: port)
        }
    }

    override func driverReady() {
        control()
        for port in usablePorts {
            takeReceiveBuffers(ofPort: port)
            transmit(fromPort: port)
        }
    }

    override func resetDeviceSpecific() {
        for port in ports.indices {
            ports[port].receiveBuffers = []
            ports[port].input = []
        }
        controlBuffers = []
        messages = []
    }

    // Nil while the queue is not the device's to use, or once its ring needs a reset.
    private func take(from queue: Int) -> [Virtqueue.Chain]? {
        guard isDriverReady, !isQuiesced else { return nil }
        do {
            return try queues[queue].takeAvailable(from: memory)
        } catch {
            needsReset()
            return nil
        }
    }

    private func transmit(fromPort port: Int) {
        let queue = Queue.transmit(ofPort: port)
        guard let sent = take(from: queue) else { return }
        for chain in sent {
            let bytes = Virtqueue.read(chain, from: memory, limit: Self.largestWrite)
            if !bytes.isEmpty {
                bytes.withUnsafeBytes { ports[port].output($0) }
            }
        }
        complete(sent.map { (chain: $0, written: 0) }, on: queue)
    }

    private func takeReceiveBuffers(ofPort port: Int) {
        guard let taken = take(from: Queue.receive(ofPort: port)) else { return }
        ports[port].receiveBuffers += taken
        deliver(toPort: port)
    }

    // With `deviceLock` held.
    private func deliver(toPort port: Int) {
        guard isDriverReady, !isQuiesced, usablePorts.contains(port) else { return }
        var delivered: [(chain: Virtqueue.Chain, written: Int)] = []
        while !ports[port].input.isEmpty, let chain = ports[port].receiveBuffers.first {
            ports[port].receiveBuffers.removeFirst()
            let count = min(ports[port].input.count, chain.writableLength)
            let written = Virtqueue.write(Data(ports[port].input.prefix(count)), into: chain, of: memory)
            ports[port].input.removeFirst(written)
            delivered.append((chain: chain, written: written))
        }
        complete(delivered, on: Queue.receive(ofPort: port))
    }

    // MARK: - Control queues (5.3.6.2)

    private func control() {
        guard negotiatedFeatures & Self.multiport != 0, let sent = take(from: Queue.controlTransmit) else { return }
        for chain in sent {
            if let message = Message(Virtqueue.read(chain, from: memory, limit: Message.size)) {
                answer(message)
            }
        }
        complete(sent.map { (chain: $0, written: 0) }, on: Queue.controlTransmit)
        guard messages.count <= Self.messageLimit else { return needsReset() }
        guard let taken = take(from: Queue.controlReceive) else { return }
        controlBuffers += taken
        var delivered: [(chain: Virtqueue.Chain, written: Int)] = []
        while let message = messages.first, let chain = controlBuffers.first {
            controlBuffers.removeFirst()
            guard chain.writableLength >= Message.size else {
                delivered.append((chain: chain, written: 0))
                continue
            }
            messages.removeFirst()
            delivered.append((chain: chain, written: Virtqueue.write(message.bytes, into: chain, of: memory)))
        }
        complete(delivered, on: Queue.controlReceive)
    }

    private func answer(_ message: Message) {
        switch message.event {
        case Message.Event.deviceReady where message.value == 1:
            messages += ports.indices.map { Message(port: UInt32($0), event: Message.Event.portAdd, value: 1) }
        case Message.Event.portReady where message.value == 1 && message.port < UInt32(ports.count):
            messages.append(Message(port: message.port, event: Message.Event.consolePort, value: 1))
            messages.append(Message(port: message.port, event: Message.Event.portOpen, value: 1))
        default:
            break
        }
        // A driver that asks on without taking the answers needs a reset, which the caller tells it.
        messages = Array(messages.prefix(Self.messageLimit + 1))
    }

    // MARK: - Saved state (ADR-0064)

    struct SavedPort: Codable, Equatable, Sendable {
        var receiveHeads: [UInt16]
        var input: [UInt8]
    }

    struct SavedState: Codable, Equatable, Sendable {
        var transport: TransportState
        var ports: [SavedPort]
        var controlHeads: [UInt16]
        var messages: [Message]
    }

    func quiesce() {
        quiesceTransport()
    }

    func resume() {
        resumeTransport()
        deviceLock.withLock { driverReady() }
    }

    func capture() -> DeviceState {
        deviceLock.withLock {
            .console(
                SavedState(
                    transport: capturedTransport(),
                    ports: ports.map { SavedPort(receiveHeads: $0.receiveBuffers.map(\.head), input: $0.input) },
                    controlHeads: controlBuffers.map(\.head), messages: messages))
        }
    }

    func restore(_ saved: DeviceState) throws {
        let name = "the virtio console"
        guard case .console(let saved) = saved else { throw DeviceState.mismatch(name, saved) }
        guard saved.ports.count == ports.count else {
            throw DeviceState.invalid(name, "had \(saved.ports.count) ports and has \(ports.count)")
        }
        try deviceLock.withLock {
            try restoreTransport(saved.transport, device: name)
            func chains(_ heads: [UInt16], on queue: Int) throws -> [Virtqueue.Chain] {
                guard !heads.isEmpty else { return [] }
                guard queues.indices.contains(queue), heads.count <= Int(queues[queue].size) else {
                    throw DeviceState.invalid(name, "holds more buffers than its queue")
                }
                do {
                    return try heads.map { try queues[queue].heldChain(from: $0, in: memory) }
                } catch {
                    throw DeviceState.invalid(name, "holds a buffer its ring does not describe")
                }
            }
            guard saved.ports.allSatisfy({ $0.input.count <= Self.inputLimit }),
                saved.messages.count <= Self.messageLimit + 1
            else { throw DeviceState.invalid(name, "holds too much input") }
            for (index, port) in saved.ports.enumerated() {
                ports[index].receiveBuffers = try chains(port.receiveHeads, on: Queue.receive(ofPort: index))
                ports[index].input = port.input
            }
            controlBuffers = try chains(saved.controlHeads, on: Queue.controlReceive)
            messages = saved.messages
        }
    }
}
