import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Testing

@testable import OSMatesHypervisor

// The test plays Linux's virtio_console on port 0, without features (VIRTIO 1.3, 5.3, ADR-0223).
@Suite(.timeLimit(.minutes(1))) final class VirtioConsoleTests {
    let driver = VirtioDriver()
    let transmitted = Locked<[UInt8]>([])
    var device: VirtioConsole!

    init() {
        device = makeDevice()
        driver.attach(device)
    }

    deinit {
        device.stop()
    }

    func makeDevice() -> VirtioConsole {
        let sender = driver.interruptSender
        return VirtioConsole(
            memory: driver.memory, output: { [transmitted] bytes in transmitted.withLock { $0 += bytes } },
            interruptLine: sender.line, sendMessage: sender.message)
    }

    // In the device's place, as the machine's own does.
    func makeDevice(output: @escaping @Sendable (UnsafeRawBufferPointer) -> Void) -> VirtioConsole {
        let sender = driver.interruptSender
        let console = VirtioConsole(
            memory: driver.memory, output: output, interruptLine: sender.line, sendMessage: sender.message)
        device.stop()
        device = console
        return console
    }

    func start() {
        driver.start(features: VirtioPCIFunction.version1, queueSizes: [16, 16])
    }

    func give(receiveBuffers count: Int, of room: Int = 4096) {
        for _ in 0..<count {
            driver.post(on: VirtioConsole.Queue.receive, writable: [driver.room(room)])
        }
        driver.notify(VirtioConsole.Queue.receive)
    }

    func send(_ text: String) {
        driver.post(on: VirtioConsole.Queue.transmit, readable: [driver.buffer(Array(text.utf8))])
        driver.notify(VirtioConsole.Queue.transmit)
    }

    // What the device wrote into receive buffers since the last call.
    func received() -> String {
        let bytes = driver.used(on: VirtioConsole.Queue.receive).flatMap { head, written in
            driver.read(driver.buffers(ofChain: head, on: VirtioConsole.Queue.receive)[0], count: written)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    @Test func describesItself() {
        #expect(device.readConfiguration(at: 0, width: 4) == 0x1043_1AF4, "virtio-console, non-transitional")
        #expect(device.readConfiguration(at: 0x08, width: 4) >> 8 == 0x07_8000, "other communications device")
        #expect(driver.offeredFeatures & 0b111 == 0, "no size, ports or emergency write")
    }

    // FEATURES_OK does not stick for such a driver, which sets DRIVER_OK all the same.
    @Test func aDriverThatClaimsPortsTheDeviceNeverOfferedGetsNone() {
        driver.start(features: VirtioPCIFunction.version1 | VirtioConsole.multiport, queueSizes: [16, 16])
        #expect(driver.common(0x14, width: 1) == 7, "DRIVER_OK without FEATURES_OK")
        #expect(device.negotiatedFeatures == VirtioPCIFunction.version1)
        send("still here")
        #expect(transmitted.withLock { String(decoding: $0, as: UTF8.self) } == "still here")
    }

    // Linux's hvc console spins until each write comes back, so it comes back on the notifying thread.
    @Test func passesOnWhatTheGuestWritesAtOnce() {
        start()
        send("OSMATES_PROGRESS 10\r\n")
        #expect(String(decoding: transmitted.value, as: UTF8.self) == "OSMATES_PROGRESS 10\r\n")
        #expect(driver.used(on: VirtioConsole.Queue.transmit).map(\.written) == [0])
    }

    @Test func inputWaitsForReceiveBuffers() {
        start()
        device.receive(Data("root\n".utf8))
        device.receive(Data("pw\n".utf8))
        #expect(received() == "")
        give(receiveBuffers: 1)
        #expect(received() == "root\npw\n")
        device.receive(Data("x".utf8))
        give(receiveBuffers: 1)
        #expect(received() == "x")
    }

    @Test func spreadsInputOverSmallBuffers() {
        start()
        give(receiveBuffers: 3, of: 2)
        device.receive(Data("hello".utf8))
        #expect(received() == "hello")
    }

    @Test func aResetDropsBuffersAndInput() {
        start()
        device.receive(Data("lost".utf8))
        driver.setCommon(0x14, 0, width: 1)
        start()
        give(receiveBuffers: 1)
        #expect(received() == "")
    }

    @Test func aRestoreKeepsBuffersAndInput() throws {
        start()
        give(receiveBuffers: 2)
        device.quiesce()
        device.receive(Data("typed".utf8))
        let saved = device.capture()
        let restored = makeDevice()
        defer { restored.stop() }
        try restored.restore(saved)
        #expect(restored.capture() == saved)
        driver.takeUp(restored)
        restored.resume()
        #expect(received() == "typed")
    }

    @Test func refusesAnotherDevicesState() {
        let other = makeDevice()
        defer { other.stop() }
        #expect(throws: HypervisorError.self) { try other.restore(.stateless) }
    }

    // A Linux guest has its socket device and its console; the console takes a disk's slot.
    @Test func takesTheSlotAfterTheSocket() throws {
        let slots = try #require(PCISlots(diskCount: 2, socket: true, console: true))
        #expect(slots.socket == 7 && slots.console == 8)
        #expect(PCISlots(diskCount: 2, socket: true)?.console == nil)
        #expect(PCISlots(diskCount: 25, socket: true, console: true)?.console == 31)
        #expect(PCISlots(diskCount: 26, socket: true, console: true) == nil)
    }

    // The engine hands the prompts the console's own output, and their replies reach the guest's receive buffers.
    @Test func typesAConsoleSignIn() async throws {
        let signIn = ConsoleSignIn(prompt: "archlinux login:", user: "root", password: "pw", command: "sh /run/setup")
        let typedInto = Locked<VirtioConsole?>(nil)
        let prompts = ConsolePrompts(.signIn(signIn), type: { reply in typedInto.value?.receive(reply) })
        let watched = makeDevice(output: { prompts.read($0) })
        typedInto.withLock { $0 = watched }
        driver.takeUp(watched)
        start()
        give(receiveBuffers: 4)
        let exchange = [
            ("\r\narchlinux login: ", "root\n"), ("Password: ", "pw\n"), ("\r\n[root@archiso ~]# ", "sh /run/setup\n"),
        ]
        for (shown, reply) in exchange {
            send(shown)
            let deadline = ContinuousClock.now + .seconds(10)
            var seen = ""
            while seen != reply, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
                seen += received()
            }
            #expect(seen == reply)
        }
        #expect(prompts.isDone)
    }
}

// The test plays Linux's virtio_console with VIRTIO_CONSOLE_F_MULTIPORT (VIRTIO 1.3, 5.3.6.2).
@Suite(.timeLimit(.minutes(1))) final class VirtioConsolePortsTests {
    typealias Message = VirtioConsole.Message
    typealias Event = VirtioConsole.Message.Event

    static let ports = 3
    let driver = VirtioDriver()
    let transmitted = Locked<[Int: [UInt8]]>([:])
    var device: VirtioConsole!

    init() {
        device = makeDevice()
        driver.attach(device)
    }

    func makeDevice(ports: Int = VirtioConsolePortsTests.ports) -> VirtioConsole {
        let sender = driver.interruptSender
        let outputs = (0..<ports).map { port -> VirtioConsole.Output in
            { [transmitted] bytes in transmitted.withLock { $0[port, default: []] += bytes } }
        }
        return VirtioConsole(
            memory: driver.memory, ports: outputs, interruptLine: sender.line, sendMessage: sender.message)
    }

    func start(controlBuffers: Int = 32) {
        driver.start(
            features: VirtioPCIFunction.version1 | VirtioConsole.multiport,
            queueSizes: [UInt16](repeating: 64, count: 2 * Self.ports + 2))
        giveControl(controlBuffers)
    }

    func giveControl(_ count: Int, of room: Int = 32) {
        for _ in 0..<count {
            driver.post(on: VirtioConsole.Queue.controlReceive, writable: [driver.room(room)])
        }
        driver.notify(VirtioConsole.Queue.controlReceive)
    }

    func tell(_ message: Message) {
        driver.post(on: VirtioConsole.Queue.controlTransmit, readable: [driver.buffer(Array(message.bytes))])
        driver.notify(VirtioConsole.Queue.controlTransmit)
    }

    func told() -> [Message] {
        received(on: VirtioConsole.Queue.controlReceive).compactMap { Message(Data($0)) }
    }

    func received(on queue: Int) -> [[UInt8]] {
        driver.used(on: queue).map { head, written in
            driver.read(driver.buffers(ofChain: head, on: queue)[0], count: written)
        }
    }

    func give(port: Int) {
        let queue = VirtioConsole.Queue.receive(ofPort: port)
        driver.post(on: queue, writable: [driver.room(64)])
        driver.notify(queue)
    }

    @Test func offersItsPorts() {
        #expect(driver.offeredFeatures & 0b111 == VirtioConsole.multiport)
        #expect(driver.common(0x12, width: 2) == UInt64(2 * Self.ports + 2))
        #expect(driver.configuration(4, width: 4) == UInt64(Self.ports))
        #expect(VirtioConsole.Queue.receive(ofPort: 1) == 4 && VirtioConsole.Queue.transmit(ofPort: 1) == 5)
    }

    // Linux numbers its hvc devices in the order the ports become consoles.
    @Test func everyPortBecomesAConsoleInOrder() {
        start()
        tell(Message(port: 0, event: Event.deviceReady, value: 1))
        #expect(told() == (0..<3).map { Message(port: $0, event: Event.portAdd, value: 1) })
        for port in 0..<UInt32(3) {
            tell(Message(port: port, event: Event.portReady, value: 1))
        }
        #expect(
            told()
                == (0..<3).flatMap {
                    [
                        Message(port: $0, event: Event.consolePort, value: 1),
                        Message(port: $0, event: Event.portOpen, value: 1),
                    ]
                })
    }

    // U-Boot's driver waits for the ports before it sets DRIVER_OK; hvc0 alone keeps to the order of 3.1.1.
    @Test func answersBeforeTheDriverIsReady() {
        driver.start(
            features: VirtioPCIFunction.version1 | VirtioConsole.multiport,
            queueSizes: [UInt16](repeating: 64, count: 2 * Self.ports + 2), ready: false)
        giveControl(8)
        tell(Message(port: 0, event: Event.deviceReady, value: 1))
        #expect(told().count == Self.ports)
        #expect(!makeDevice(ports: 1).servesBeforeDriverOK)
    }

    @Test func messagesWaitForBuffers() {
        start(controlBuffers: 0)
        tell(Message(port: 0, event: Event.deviceReady, value: 1))
        #expect(told().isEmpty)
        giveControl(1, of: 4)
        #expect(told().isEmpty, "a buffer too small for a message comes back empty")
        giveControl(3)
        #expect(told().map(\.port) == [0, 1, 2])
    }

    @Test func keepsThePortsApart() {
        start()
        let queue = VirtioConsole.Queue.transmit(ofPort: 2)
        driver.post(on: queue, readable: [driver.buffer(Array("two".utf8))])
        driver.notify(queue)
        #expect(transmitted.value == [2: Array("two".utf8)])
        give(port: 0)
        give(port: 1)
        device.receive(Data("one".utf8), onPort: 1)
        #expect(received(on: VirtioConsole.Queue.receive(ofPort: 1)) == [Array("one".utf8)])
        #expect(received(on: VirtioConsole.Queue.receive(ofPort: 0)).isEmpty)
        device.receive(Data("none".utf8), onPort: 7)
    }

    // Reports the guest does not take don't pile up.
    @Test func anOfferWaitsOnlyOnce() {
        driver.start(
            features: VirtioPCIFunction.version1 | VirtioConsole.multiport,
            queueSizes: [UInt16](repeating: 64, count: 2 * Self.ports + 2))
        device.offer(Data("first".utf8), onPort: 1)
        device.offer(Data("second".utf8), onPort: 1)
        give(port: 1)
        #expect(received(on: VirtioConsole.Queue.receive(ofPort: 1)) == [Array("first".utf8)])
    }

    // A firmware without the feature has port 0 alone.
    @Test func withoutTheFeatureOnlyTheFirstPortWorks() {
        driver.start(
            features: VirtioPCIFunction.version1, queueSizes: [UInt16](repeating: 64, count: 2 * Self.ports + 2))
        for port in 0..<2 {
            let queue = VirtioConsole.Queue.transmit(ofPort: port)
            driver.post(on: queue, readable: [driver.buffer([UInt8(port)])])
            driver.notify(queue)
        }
        tell(Message(port: 0, event: Event.deviceReady, value: 1))
        giveControl(4)
        #expect(transmitted.value == [0: [0]])
        #expect(told().isEmpty)
    }

    @Test func ignoresPortsAndMessagesItLacks() {
        start()
        tell(Message(port: 3, event: Event.portReady, value: 1))
        tell(Message(port: .max, event: Event.portReady, value: 1))
        tell(Message(port: 0, event: 99, value: 1))
        driver.post(on: VirtioConsole.Queue.controlTransmit, readable: [driver.buffer([1, 2, 3])])
        driver.notify(VirtioConsole.Queue.controlTransmit)
        #expect(told().isEmpty)
        #expect(driver.common(0x14, width: 1) & 0x40 == 0)
    }

    @Test func aDriverThatNeverTakesItsAnswersNeedsAReset() {
        start(controlBuffers: 0)
        for _ in 0...VirtioConsole.messageLimit {
            tell(Message(port: 0, event: Event.portReady, value: 1))
        }
        #expect(driver.common(0x14, width: 1) & 0x40 != 0)
    }

    @Test func aRestoreKeepsEachPort() throws {
        start(controlBuffers: 1)
        tell(Message(port: 0, event: Event.deviceReady, value: 1))
        _ = told()
        give(port: 1)
        device.quiesce()
        device.receive(Data("typed".utf8), onPort: 1)
        let saved = device.capture()
        let restored = makeDevice()
        try restored.restore(saved)
        #expect(restored.capture() == saved)
        driver.takeUp(restored)
        restored.resume()
        #expect(received(on: VirtioConsole.Queue.receive(ofPort: 1)) == [Array("typed".utf8)])
        giveControl(4)
        #expect(told().map(\.port) == [1, 2])
        #expect(throws: HypervisorError.self) { try makeDevice(ports: 2).restore(saved) }
    }
}

// The PL011's and hvc0's lines in one log (ADR-0223).
@Suite(.timeLimit(.minutes(1))) struct ConsoleMergeTests {
    let url = URL(filePath: "/machines/dev/serial.log")

    func merged() throws -> (ConsoleMerge, FakeConsoleLog, Locked<[String]>) {
        let logs = FakeConsoleLogs()
        let lines = Locked<[String]>([])
        let merge = ConsoleMerge(log: try logs.open(url) { line in lines.withLock { $0.append(line) } })
        return (merge, try #require(logs.log(at: url)), lines)
    }

    func append(_ text: String, to merge: ConsoleMerge, from source: ConsoleMerge.Source) {
        Array(text.utf8).withUnsafeBytes { merge.append($0, from: source) }
    }

    func text(_ log: FakeConsoleLog) -> String {
        String(decoding: log.bytes, as: UTF8.self)
    }

    // The PL011 writes a byte at a time; hvc0's line never lands inside it.
    @Test func keepsEachSourcesLinesWhole() throws {
        let (merge, log, lines) = try merged()
        for character in "[    1.0] Linux" {
            append(String(character), to: merge, from: .uart)
        }
        append("Installing the desktop, 40%\r\n", to: merge, from: .virtio)
        append("\n", to: merge, from: .uart)
        #expect(text(log) == "Installing the desktop, 40%\r\n[    1.0] Linux\n")
        #expect(lines.value == ["Installing the desktop, 40%", "[    1.0] Linux"])
        merge.close()
    }

    @Test func writesAPromptAfterQuiet() async throws {
        let (merge, log, _) = try merged()
        append("archlinux login: ", to: merge, from: .virtio)
        #expect(text(log) == "")
        try await eventually(every: .milliseconds(20)) { !text(log).isEmpty }
        #expect(text(log) == "archlinux login: ")
        merge.close()
    }

    @Test func cutsALongLineAtAKiB() throws {
        let (merge, log, _) = try merged()
        append(String(repeating: "x", count: ConsoleMerge.lineLimit + 10), to: merge, from: .virtio)
        #expect(log.bytes.count == ConsoleMerge.lineLimit)
        merge.close()
        #expect(log.bytes.count == ConsoleMerge.lineLimit + 10)
    }

    @Test func theEndWritesWhatWaitsAndCloses() throws {
        let (merge, log, _) = try merged()
        append("Kernel panic - not syncing", to: merge, from: .uart)
        append("login: ", to: merge, from: .virtio)
        merge.close()
        #expect(text(log) == "Kernel panic - not syncinglogin: ")
        #expect(log.isClosed)
        append("late\n", to: merge, from: .uart)
        #expect(text(log) == "Kernel panic - not syncinglogin: ")
    }
}
