import Foundation
import OSMatesTesting

@testable import OSMatesHypervisor

// `virtio-balloon`: what a Linux guest reports free, and what it puts in a balloon that asks for nothing (ADR-0294).
enum VirtioBalloonFuzz {
    enum Operation: Int, CaseIterable {
        case report, restore
    }

    static let target = FuzzTarget(
        name: "virtio-balloon", maximumSize: 4096, words: [5, 2, 4, 32, 0x20_0000, 0x40_0000], seeds: seeds
    ) { bytes in
        var input = FuzzInput(bytes)
        let driving = VirtioFuzz.Driving(maximums: VirtioBalloon.queueSizes, offered: VirtioBalloon.reporting)
        let memory = driving.driver.memory
        let sender = driving.driver.interruptSender
        func makeDevice() -> VirtioBalloon {
            VirtioBalloon(
                memory: memory,
                giveBack: { block in
                    // Zeroed as the engine's is, the rings of a guest that reports them with it.
                    guard block % GuestRAM.block == 0, let host = memory.host(block, count: Int(GuestRAM.block)) else {
                        fatalError("virtio-balloon: gave back \(String(block, radix: 16)), no block of the memory")
                    }
                    memset(host, 0, Int(GuestRAM.block))
                    return .returned
                },
                failed: { fatalError("virtio-balloon: \($0)") }, interruptLine: sender.line,
                sendMessage: sender.message)
        }
        var device = makeDevice()
        driving.driver.attach(device)
        defer { device.stop() }
        while !input.isExhausted {
            let (common, specific) = VirtioFuzz.pick(&input, specific: Operation.allCases.count)
            if let common {
                driving.step(common, &input)
            } else {
                switch Operation.allCases[specific] {
                case .report:
                    let queue = input.choice(VirtioBalloon.queueSizes.count)
                    let buffers = (0...input.choice(4)).map { _ in
                        // By whole blocks or to the byte, in memory, across its end or past it.
                        let unit = input.flag() ? Int(GuestRAM.block) : 1
                        let start = input.flag() ? Int(input.byte() % 4) * unit : Int(input.integer(UInt32.self))
                        let length = input.flag() ? Int(input.byte() % 4) * unit : Int(input.integer(UInt32.self))
                        return VirtioDriver.Buffer(address: VirtioDriver.base + UInt64(start), length: length)
                    }
                    if queue < driving.queues, driving.driver.available > 2 << 20 {
                        driving.driver.post(on: queue, writable: buffers, indirect: input.flag())
                        driving.driver.notify(queue)
                    }
                case .restore:
                    device.quiesce()
                    let saved = device.capture()
                    let restored = makeDevice()
                    // The queues' rings are in memory the guest may have given back, which a restore can refuse.
                    if (try? restored.restore(saved)) != nil {
                        device.stop()
                        device = restored
                        driving.driver.takeUp(restored)
                    } else {
                        restored.stop()
                    }
                    device.resume()
                }
            }
            device.drain()
        }
    }

    static var seeds: [FuzzSeed] {
        func report(_ program: inout VirtioFuzz.Program, queue: Int, blocks: [(UInt8, UInt8)]) {
            program.specific(Operation.report.rawValue)
            program.program.choice(queue, of: VirtioBalloon.queueSizes.count)
            program.program.choice(blocks.count - 1, of: 4)
            for (start, length) in blocks {
                program.program.flag(true)
                program.program.flag(true)
                program.program.byte(start)
                program.program.flag(true)
                program.program.byte(length)
            }
            program.program.flag(false)
        }
        let sizes = [Int](repeating: 64, count: VirtioBalloon.queueSizes.count)
        // Linux's driver: a free block, a restore and the block again.
        var linux = VirtioFuzz.Program(specific: Operation.allCases.count)
        linux.start(sizes: sizes, vectors: true)
        report(&linux, queue: VirtioBalloon.Queue.linuxReporting, blocks: [(1, 1)])
        linux.specific(Operation.restore.rawValue)
        report(&linux, queue: VirtioBalloon.Queue.linuxReporting, blocks: [(1, 1)])

        // A guest that reports its rings, then more memory than it has, and inflates.
        var lying = VirtioFuzz.Program(specific: Operation.allCases.count)
        lying.start(sizes: sizes)
        report(&lying, queue: VirtioBalloon.Queue.inflate, blocks: [(1, 1)])
        report(&lying, queue: VirtioBalloon.Queue.reporting, blocks: [(0, 1), (1, 1)])
        lying.start(sizes: sizes)
        report(&lying, queue: VirtioBalloon.Queue.reporting, blocks: [(1, 3)])
        return [FuzzSeed("linux", linux.program.bytes), FuzzSeed("lying", lying.program.bytes)]
    }
}
