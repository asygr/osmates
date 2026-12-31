import Foundation
import OSMatesDomain
import Synchronization

// The virtio console ports an Android image for virtual machines opens by number, /dev/hvc0 on. Each exists whatever the
// host has behind it: a service whose port is missing restarts for ever, and one that nothing answers waits.
enum AndroidConsole: Int, CaseIterable, Sendable {
    case kernel, serial, log, keymaster, gatekeeper, bluetooth, gnss, location, confirmation, ultraWideband, oemLock
    case keyMint, nfc, weaver, controllerControl, controllerSerial, securityChip, cardSimulator, sensorsControl
    case sensorsData
}

// The framing of the services that answer on a port: a header of two little-endian words, the command with bit 31 clear
// and the payload's size, then the payload. An answer has bit 31 set.
final class AndroidService: Sendable {
    struct Message: Equatable, Sendable {
        var command: UInt32
        var payload: [UInt8]

        var answer: Data {
            Data(AML.bytes(command | AndroidService.response) + AML.bytes(UInt32(payload.count)) + payload)
        }
    }

    private static let headerSize = 8
    private static let response: UInt32 = 1 << 31
    private let received = Mutex<[UInt8]>([])
    private let queue: DispatchQueue
    private let accepts: @Sendable (_ command: UInt32, _ size: Int) -> Bool
    private let answer: @Sendable (Message) -> Message?
    // Called off the vCPU thread that wrote, which holds the console's lock.
    private let reply: @Sendable (Data) -> Void

    init(
        label: String, accepts: @escaping @Sendable (_ command: UInt32, _ size: Int) -> Bool,
        answer: @escaping @Sendable (Message) -> Message?, reply: @escaping @Sendable (Data) -> Void
    ) {
        queue = DispatchQueue(label: label, qos: .userInitiated)
        self.accepts = accepts
        self.answer = answer
        self.reply = reply
    }

    func read(_ bytes: UnsafeRawBufferPointer) {
        let answers = received.withLock { received -> Data in
            received.append(contentsOf: bytes)
            var answers = Data()
            while let request = take(from: &received) {
                guard let answer = answer(request) else { continue }
                answers.append(answer.answer)
            }
            return answers
        }
        guard !answers.isEmpty else { return }
        queue.async { [reply] in reply(answers) }
    }

    func reset() {
        received.withLock { $0 = [] }
    }

    // Nil until a whole request is there. What is no request empties the buffer: the port has no other framing.
    private func take(from received: inout [UInt8]) -> Message? {
        guard received.count >= Self.headerSize else { return nil }
        let (command, size) = received.withUnsafeBytes {
            (
                UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)),
                Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
            )
        }
        guard command & Self.response == 0, accepts(command, size) else {
            received = []
            return nil
        }
        let end = Self.headerSize + size
        guard received.count >= end else { return nil }
        defer { received.removeFirst(end) }
        return Message(command: command, payload: Array(received[Self.headerSize..<end]))
    }
}

// Whether the device is locked, which the bootloader asks before it verifies the image and the guest's OEM lock service
// after. The command is the field; a payload of one byte sets it, and none reads it.
final class AndroidOemLock: Sendable {
    enum Field: UInt32 {
        case allowedByCarrier, allowedByDevice, allowed, locked
    }

    struct Settings: Codable, Equatable, Sendable {
        var allowedByCarrier = true
        var allowedByDevice = false
        var isLocked = true
    }

    private let state: Mutex<Settings>

    init(settings: Settings = Settings()) {
        state = Mutex(settings)
    }

    var settings: Settings { state.withLock { $0 } }

    func restore(_ settings: Settings) {
        state.withLock { $0 = settings }
    }

    func service(reply: @escaping @Sendable (Data) -> Void) -> AndroidService {
        AndroidService(
            label: "com.osmates.hypervisor.android-oem-lock",
            accepts: { Field(rawValue: $0) != nil && $1 <= 1 }, answer: answer, reply: reply)
    }

    private func answer(_ request: AndroidService.Message) -> AndroidService.Message? {
        guard let field = Field(rawValue: request.command) else { return nil }
        let result = state.withLock { settings in
            request.payload.first.map { Self.set(field, to: $0 != 0, in: &settings) } ?? Self.read(field, of: settings)
        }
        return .init(command: request.command, payload: [result ? 1 : 0])
    }

    private static func read(_ field: Field, of settings: Settings) -> Bool {
        switch field {
        case .allowedByCarrier: settings.allowedByCarrier
        case .allowedByDevice: settings.allowedByDevice
        case .allowed: settings.allowedByCarrier && settings.allowedByDevice
        case .locked: settings.isLocked
        }
    }

    // Whether it was set: an unlock needs both permissions, and `allowed` is their sum.
    private static func set(_ field: Field, to value: Bool, in settings: inout Settings) -> Bool {
        switch field {
        case .allowedByCarrier: settings.allowedByCarrier = value
        case .allowedByDevice: settings.allowedByDevice = value
        case .allowed: return false
        case .locked:
            guard value || read(.allowed, of: settings) else { return false }
            settings.isLocked = value
        }
        return true
    }
}

// The sensors of a phone standing upright and still, as Cuttlefish's host side has them (sensors_hal_proxy.cpp and
// sensors_simulator.cpp). The guest's sensor service asks which there are on one port before it starts, and
// system_server waits for it; from then on they report every second on the other.
final class AndroidSensors: Sendable {
    private enum Sensor: Int, CaseIterable {
        case acceleration = 0
        case gyroscope = 1
        case magnetic = 2
        case temperature = 4
        case proximity = 5
        case light = 6
        case pressure = 7
        case humidity = 8

        // In the units of Android's sensor types. Without a distance the lock screen takes every touch for one in a
        // pocket.
        var reading: String {
            switch self {
            case .acceleration: "acceleration:0:9.80665:0"
            case .gyroscope: "gyroscope:0:0:0"
            case .magnetic: "magnetic:0:5.9:-48.4"
            case .light: "light:1000"
            case .pressure: "pressure:1013.25"
            case .temperature: "temperature:25"
            case .proximity: "proximity:1"
            case .humidity: "humidity:40"
            }
        }
    }

    private static let update: UInt32 = 2
    private static let largestRequest = 256

    private let timer = Mutex<(any DispatchSourceTimer)?>(nil)
    private let queue = DispatchQueue(label: "com.osmates.hypervisor.android-sensors", qos: .utility)
    private let interval: DispatchTimeInterval
    private let report: @Sendable (Data) -> Void

    init(interval: DispatchTimeInterval = .seconds(1), report: @escaping @Sendable (Data) -> Void) {
        self.interval = interval
        self.report = report
    }

    deinit {
        stop()
    }

    var isReporting: Bool { timer.withLock { $0 != nil } }

    func service(reply: @escaping @Sendable (Data) -> Void) -> AndroidService {
        AndroidService(
            label: "com.osmates.hypervisor.android-sensor-list", accepts: { $1 <= Self.largestRequest },
            answer: { [weak self] request in
                guard request.payload.starts(with: Array("list-sensors".utf8)) else { return nil }
                self?.start()
                let mask = Sensor.allCases.reduce(0) { $0 | 1 << $1.rawValue }
                return Self.message("\(mask)")
            }, reply: reply)
    }

    func start() {
        timer.withLock { [queue, interval, report] timer in
            guard timer == nil else { return }
            let reports = Sensor.allCases.map(\.reading).reduce(into: Data()) { reports, reading in
                reports.append(Self.message(reading).answer)
            }
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(100))
            source.setEventHandler { report(reports) }
            source.activate()
            timer = source
        }
    }

    func stop() {
        timer.withLock { timer in
            timer?.cancel()
            timer = nil
        }
    }

    private static func message(_ text: String) -> AndroidService.Message {
        .init(command: update, payload: Array("\(text)\n".utf8))
    }
}

// The host's side of the ports it answers on.
final class AndroidServices: Resettable, Sendable {
    struct SavedState: Codable, Equatable, Sendable {
        var lock: AndroidOemLock.Settings
        var reportsSensors: Bool
        var turn = ScreenTurn.none
    }

    private let lock: AndroidOemLock
    private let sensors: AndroidSensors
    private let location: AndroidLocationService
    private let screen: AndroidScreen
    private let services: [AndroidConsole: AndroidService]

    init(
        lock settings: AndroidOemLock.Settings, location place: MachineLocation? = nil, screen: AndroidScreen,
        reply: @escaping @Sendable (AndroidConsole, Data) -> Void,
        report: @escaping @Sendable (AndroidConsole, Data) -> Void
    ) {
        lock = AndroidOemLock(settings: settings)
        self.screen = screen
        sensors = AndroidSensors { report(.sensorsData, $0) }
        location = AndroidLocationService(place: place) { report(.location, $0) }
        services = [
            .oemLock: lock.service { reply(.oemLock, $0) },
            .sensorsControl: sensors.service { reply(.sensorsControl, $0) },
        ]
    }

    func set(_ place: MachineLocation?) {
        location.set(place)
    }

    func output(of port: AndroidConsole) -> VirtioConsole.Output? {
        switch port {
        case .kernel: return { [screen] in screen.read($0) }
        case .location: return { [location] in location.read($0) }
        default:
            guard let service = services[port] else { return nil }
            return { service.read($0) }
        }
    }

    // The device stays locked or unlocked; its sensor service asks again, and its screen starts upright.
    func reset() {
        sensors.stop()
        location.reset()
        screen.reset()
        for service in services.values {
            service.reset()
        }
    }

    func stop() {
        sensors.stop()
    }

    var saved: SavedState {
        SavedState(lock: lock.settings, reportsSensors: sensors.isReporting, turn: screen.turn)
    }

    func restore(_ saved: SavedState) {
        lock.restore(saved.lock)
        screen.restore(saved.turn)
        if saved.reportsSensors { sensors.start() }
    }
}

// What an Android machine has in place of a PC's disks and one console: its disks are virtio, which its bootloader and
// kernel have drivers for, and its console has a port for each service.
struct AndroidBoard: Sendable {
    // The bytes the guest writes on a port; one without is dropped.
    var outputs: [AndroidConsole: VirtioConsole.Output] = [:]
    var lock = AndroidOemLock.Settings()
    // Cards whose link is down, before the machine's own. The image renames its first card for a modem, and gives the
    // second to no app: its connectivity overlay calls that network restricted.
    var spareNetworkCards = ["02:4f:53:4d:00:01", "02:4f:53:4d:00:02"].compactMap { MACAddress($0) }
}
