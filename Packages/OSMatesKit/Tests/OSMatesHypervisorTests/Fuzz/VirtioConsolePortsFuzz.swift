import Foundation
import OSMatesTesting
import Synchronization

@testable import OSMatesHypervisor

// `virtio-console-ports`: a console with several ports, its control messages and what crosses between ports (ADR-0296).
enum VirtioConsolePortsFuzz {
    enum Operation: Int, CaseIterable {
        case control, takeControl, transmit, receive, input, offer, restore
    }

    static let ports = 4
    static let queues = 2 * ports + 2
    static let events: [UInt16] = [
        VirtioConsole.Message.Event.deviceReady, VirtioConsole.Message.Event.portReady,
        VirtioConsole.Message.Event.portOpen,
    ]
    static let rooms = [1, 8, 64, 4096]

    static let target = FuzzTarget(
        name: "virtio-console-ports", maximumSize: 4096, words: [VirtioConsole.multiport, 3, 6, 1 << 16, 1 << 20],
        seeds: seeds
    ) { bytes in
        var input = FuzzInput(bytes)
        let driving = VirtioFuzz.Driving(
            maximums: [UInt16](repeating: VirtioConsole.queueSize, count: queues), offered: VirtioConsole.multiport)
        let sender = driving.driver.interruptSender
        let written = Mutex([[UInt8]](repeating: [], count: ports))
        func makeDevice() -> VirtioConsole {
            let outputs = (0..<ports).map { port -> VirtioConsole.Output in
                return { bytes in written.withLock { $0[port] += bytes } }
            }
            return VirtioConsole(
                memory: driving.driver.memory, ports: outputs, interruptLine: sender.line, sendMessage: sender.message)
        }
        var device = makeDevice()
        driving.driver.attach(device)
        defer { device.stop() }
        let ledger = VirtioLedger(name: "virtio-console-ports", driving: driving)
        var sent = [[UInt8]](repeating: [], count: ports)
        var given = [[UInt8]](repeating: [], count: ports)
        var delivered = [Int](repeating: 0, count: ports)
        while !input.isExhausted {
            let (common, specific) = VirtioFuzz.pick(&input, specific: Operation.allCases.count)
            if let common {
                ledger.note(common)
                driving.step(common, &input)
                continue
            }
            switch Operation.allCases[specific] {
            case .control:
                var message = input.bytes(upTo: 16)
                if input.flag() {
                    let port = UInt32(input.choice(ports + 1))
                    let event = events[input.choice(events.count)]
                    message = Array(VirtioConsole.Message(port: port, event: event, value: input.flag() ? 1 : 0).bytes)
                }
                let queue = VirtioConsole.Queue.controlTransmit
                if ledger.post(on: queue, readable: [message], writable: [], indirect: input.flag()) {
                    driving.driver.notify(queue)
                }
            case .takeControl:
                take(&input, on: VirtioConsole.Queue.controlReceive, ledger, driving)
            case .transmit:
                let port = input.choice(ports)
                let line = input.bytes(upTo: 512)
                let queue = VirtioConsole.Queue.transmit(ofPort: port)
                if ledger.post(on: queue, readable: [line], writable: [], indirect: input.flag()) {
                    sent[port] += line
                    driving.driver.notify(queue)
                }
            case .receive:
                take(&input, on: VirtioConsole.Queue.receive(ofPort: input.choice(ports)), ledger, driving)
            case .input, .offer:
                let port = input.choice(ports + 1)
                let bytes = input.bytes(upTo: 1024)
                if port < ports { given[port] += bytes }
                if Operation.allCases[specific] == .input {
                    device.receive(Data(bytes), onPort: port)
                } else {
                    device.offer(Data(bytes), onPort: port)
                }
            case .restore:
                restore(&device, makeDevice(), ledger, driving)
            }
            guard ledger.isTrusted else { continue }
            let passed = written.withLock { $0 }
            for port in 0..<ports {
                guard sent[port].starts(with: passed[port]) else {
                    fatalError("virtio-console-ports: port \(port) passed on what it was not sent")
                }
                _ = ledger.returned(on: VirtioConsole.Queue.transmit(ofPort: port))
                for (_, count) in ledger.returned(on: VirtioConsole.Queue.receive(ofPort: port)) {
                    delivered[port] += count
                }
                guard delivered[port] <= given[port].count else {
                    fatalError("virtio-console-ports: port \(port) delivered more than it was given")
                }
            }
            _ = ledger.returned(on: VirtioConsole.Queue.controlTransmit)
            checkMessages(ledger)
        }
    }

    static func take(
        _ input: inout FuzzInput, on queue: Int, _ ledger: VirtioLedger, _ driving: VirtioFuzz.Driving
    ) {
        for _ in 0...input.choice(16) {
            let room = rooms[input.choice(rooms.count)]
            _ = ledger.post(on: queue, readable: [], writable: [room], indirect: input.flag())
        }
        if driving.queues > queue { driving.driver.notify(queue) }
    }

    // Whole messages of the device's own, on ports it has.
    static func checkMessages(_ ledger: VirtioLedger) {
        for (chain, count) in ledger.returned(on: VirtioConsole.Queue.controlReceive) where count > 0 {
            guard let message = VirtioConsole.Message(Data(ledger.bytes(of: chain, count: count))),
                count == VirtioConsole.Message.size, message.port < UInt32(ports), message.value == 1,
                [
                    VirtioConsole.Message.Event.portAdd, VirtioConsole.Message.Event.consolePort,
                    VirtioConsole.Message.Event.portOpen,
                ].contains(message.event)
            else { fatalError("virtio-console-ports: a control message of \(count) bytes that is none") }
        }
    }

    // A buffer whose descriptors the guest changed after the device took it is refused (ADR-0103 point 9).
    static func restore(
        _ device: inout VirtioConsole, _ restored: VirtioConsole, _ ledger: VirtioLedger,
        _ driving: VirtioFuzz.Driving
    ) {
        device.quiesce()
        do {
            try restored.restore(device.capture())
        } catch {
            guard !ledger.isTrusted else {
                fatalError("virtio-console-ports: a state the device saved did not restore: \(error)")
            }
            restored.stop()
            device.resume()
            return
        }
        device.stop()
        device = restored
        driving.driver.takeUp(restored)
        restored.resume()
    }

    static var seeds: [FuzzSeed] {
        let specific = Operation.allCases.count
        let sizes = [Int](repeating: 64, count: queues)
        func take(_ program: inout VirtioFuzz.Program, _ operation: Operation, port: Int? = nil, room: Int) {
            program.specific(operation.rawValue)
            if let port { program.program.choice(port, of: ports) }
            program.program.choice(15, of: 16)
            for _ in 0..<16 {
                program.program.choice(room, of: rooms.count)
                program.program.flag(false)
            }
        }
        func control(_ program: inout VirtioFuzz.Program, port: Int, event: Int) {
            program.specific(Operation.control.rawValue)
            program.program.bytes([])
            program.program.flag(true)
            program.program.choice(port, of: ports + 1)
            program.program.choice(event, of: events.count)
            program.program.flag(true)
            program.program.flag(false)
        }
        func transmit(_ program: inout VirtioFuzz.Program, port: Int, _ line: String) {
            program.specific(Operation.transmit.rawValue)
            program.program.choice(port, of: ports)
            program.program.bytes(Array(line.utf8))
            program.program.flag(false)
        }

        // Linux's driver: the ports added and opened, a line on two of them, bytes of the host's on both and a restore.
        var linux = VirtioFuzz.Program(specific: specific)
        linux.start(sizes: sizes, vectors: true)
        take(&linux, .takeControl, room: 1)
        control(&linux, port: 0, event: 0)
        for port in 0..<ports {
            take(&linux, .receive, port: port, room: 3)
            control(&linux, port: port, event: 1)
        }
        transmit(&linux, port: 0, "init: starting service\r\n")
        transmit(&linux, port: 3, "list-sensors")
        for operation in [Operation.input, .offer, .restore, .input] {
            linux.specific(operation.rawValue)
            guard operation != .restore else { continue }
            linux.program.choice(3, of: ports + 1)
            linux.program.bytes(Array("acceleration:0:9.8:0\n".utf8))
        }

        // A driver that asks before it takes an answer, on a port the device does not have too.
        var asking = VirtioFuzz.Program(specific: specific)
        asking.start(sizes: sizes)
        for _ in 0..<8 { control(&asking, port: 0, event: 0) }
        control(&asking, port: ports, event: 1)
        asking.specific(Operation.restore.rawValue)
        take(&asking, .takeControl, room: 0)
        take(&asking, .takeControl, room: 2)
        return [FuzzSeed("linux", linux.program.bytes), FuzzSeed("asking", asking.program.bytes)]
    }
}
