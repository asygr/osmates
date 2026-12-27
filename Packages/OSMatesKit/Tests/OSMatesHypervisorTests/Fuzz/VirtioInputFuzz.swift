import Foundation
import OSMatesDomain
import OSMatesTesting

@testable import OSMatesHypervisor

// `virtio-input`: a touchscreen as a driver and the person's fingers reach it (ADR-0295).
enum VirtioInputFuzz {
    enum Operation: Int, CaseIterable {
        case events, status, touch, release, restore
    }

    static let target = FuzzTarget(
        name: "virtio-input", maximumSize: 4096, words: [0x10, 0x11, 0x12, 0x35, 0x39, 0x14A, 1 << 16], seeds: seeds
    ) { bytes in
        var input = FuzzInput(bytes)
        let driving = VirtioFuzz.Driving(maximums: [64, 64], offered: 0)
        let sender = driving.driver.interruptSender
        func makeDevice() -> VirtioTouchscreen {
            VirtioTouchscreen(
                memory: driving.driver.memory, index: 0, width: 1080, height: 2400, interruptLine: sender.line,
                sendMessage: sender.message)
        }
        var device = makeDevice()
        driving.driver.attach(device)
        defer { device.stop() }
        while !input.isExhausted {
            let (common, specific) = VirtioFuzz.pick(&input, specific: Operation.allCases.count)
            if let common {
                driving.step(common, &input)
                continue
            }
            switch Operation.allCases[specific] {
            case .events:
                for _ in 0...input.choice(16) {
                    let room = input.flag() ? LinuxInputEvent.size : Int(input.byte()) + 1
                    driving.post(
                        on: VirtioInput.Queue.event, readable: [], writable: [room], indirect: input.flag(),
                        notify: false)
                }
                if driving.queues > 0 { driving.driver.notify(VirtioInput.Queue.event) }
            case .status:
                driving.post(
                    on: VirtioInput.Queue.status, readable: [input.bytes(upTo: 32)], writable: [],
                    indirect: input.flag())
            case .touch:
                var places: [Int: (x: Int, y: Int)] = [:]
                for _ in 0..<input.choice(4) {
                    places[input.choice(12)] = (
                        Int(input.integer(Int16.self)), Int(input.integer(Int16.self))
                    )
                }
                device.touch(
                    places, width: Int(input.integer(UInt16.self)), height: Int(input.integer(UInt16.self)))
            case .release:
                device.releaseAll()
            case .restore:
                device.quiesce()
                guard case .input(var saved) = device.capture() else {
                    fatalError("virtio-input: another device's state")
                }
                // A buffer whose descriptors the guest changed after the device took it is refused (ADR-0103 point 9).
                saved.eventHeads.removeAll { head in
                    device.deviceLock.withLock {
                        (try? device.queues[VirtioInput.Queue.event].heldChain(
                            from: head, in: driving.driver.memory)) == nil
                    }
                }
                let restored = makeDevice()
                do {
                    try restored.restore(.input(saved))
                } catch {
                    fatalError("virtio-input: a state the device saved did not restore: \(error)")
                }
                device.stop()
                device = restored
                driving.driver.takeUp(restored)
                restored.resume()
            }
            guard device.backlog < VirtioInput.backlogLimit + VirtioTouchscreen.largestUpdate else {
                fatalError("virtio-input: \(device.backlog) events wait")
            }
        }
    }

    static var seeds: [FuzzSeed] {
        // Linux's driver: a probe of the axes, buffers, a finger that moves and lifts across a restore.
        var linux = VirtioFuzz.Program(specific: Operation.allCases.count)
        for axis: UInt8 in [0x35, 0x36] {
            linux.register(2, 0, write: UInt64(axis) << 8 | 0x12, width: 2)
            linux.register(2, 12, write: nil)
        }
        linux.start(sizes: [64, 64], vectors: true)
        for step: Int16 in 0..<3 {
            linux.specific(Operation.events.rawValue)
            linux.program.choice(15, of: 16)
            for _ in 0..<16 {
                linux.program.flag(true)
                linux.program.flag(false)
            }
            linux.specific(Operation.touch.rawValue)
            linux.program.choice(1, of: 4)
            linux.program.choice(0, of: 12)
            linux.program.integer(100 + step)
            linux.program.integer(200 + step)
            linux.program.integer(UInt16(1080))
            linux.program.integer(UInt16(2400))
        }
        linux.specific(Operation.status.rawValue)
        linux.program.bytes(LinuxInputEvent(type: LinuxInputEvent.ledType, code: 1, value: 1).bytes)
        linux.program.flag(false)
        linux.specific(Operation.restore.rawValue)
        linux.specific(Operation.release.rawValue)
        return [FuzzSeed("linux", linux.program.bytes)]
    }
}
