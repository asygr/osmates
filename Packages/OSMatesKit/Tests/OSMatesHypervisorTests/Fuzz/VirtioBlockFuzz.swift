import Darwin
import Foundation
import OSMatesTesting

@testable import OSMatesHypervisor

// `virtio-blk`: requests of any type, place and layout to a disk in memory whose volume fills and fails (ADR-0296).
enum VirtioBlockFuzz {
    enum Operation: Int, CaseIterable {
        case request, storage, settle, restore
    }

    static let types: [UInt32] = [
        VirtioBlock.RequestType.read, VirtioBlock.RequestType.write, VirtioBlock.RequestType.flush,
        VirtioBlock.RequestType.identity, VirtioBlock.RequestType.discard, VirtioBlock.RequestType.writeZeroes,
    ]
    static let diskSize = 1 << 20
    static let sectors = UInt64(diskSize / VirtioBlock.sectorSize)
    // The last is longer than the device's buffer.
    static let lengths = [1, 8, 16, VirtioBlock.bufferSize / VirtioBlock.sectorSize + 1]
    static let failures = ["read", "write", "deallocate", "sync"]
    static let errors = [EIO, ENOSPC, ENOTSUP]
    static let headerCuts = 18
    // Each starts a pool of threads.
    static let restores = 8
    static let unanswered: UInt8 = 0xEE

    static let target = FuzzTarget(
        name: "virtio-blk", maximumSize: 4096,
        words: [
            sectors, sectors - 1, UInt64(VirtioBlock.discardSectors), UInt64(VirtioBlock.zeroSectors), 512, 1 << 55,
        ],
        seeds: seeds
    ) { bytes in
        var input = FuzzInput(bytes)
        let isReadOnly = input.flag()
        let storage = ScriptedBlockStorage(
            size: diskSize, readOnly: isReadOnly, deallocationBlock: input.flag() ? 4096 : nil)
        let writes = VirtioBlock.Feature.flush | VirtioBlock.Feature.discard | VirtioBlock.Feature.writeZeroes
        let driving = VirtioFuzz.Driving(
            maximums: [VirtioBlock.queueSize, VirtioBlock.queueSize],
            offered: VirtioBlock.Feature.segmentMaximum | VirtioBlock.Feature.blockSize
                | VirtioBlock.Feature.multiqueue | (isReadOnly ? VirtioBlock.Feature.readOnly : writes))
        let sender = driving.driver.interruptSender
        func makeDevice() -> VirtioBlock {
            VirtioBlock(
                memory: driving.driver.memory, storage: storage, serial: "FUZZ", queueCount: 2,
                interruptLine: sender.line, sendMessage: sender.message, retryInterval: .milliseconds(10))
        }
        var device = makeDevice()
        driving.driver.attach(device)
        // Its threads use the guest's memory until it is closed.
        defer { withExtendedLifetime(driving) { device.close() } }
        let ledger = VirtioLedger(name: "virtio-blk", driving: driving)
        // Requests a full volume holds do not come back.
        var hasFilled = false
        var restored = 0
        while !input.isExhausted {
            let (common, specific) = VirtioFuzz.pick(&input, specific: Operation.allCases.count)
            if let common {
                ledger.note(common)
                driving.step(common, &input)
                continue
            }
            switch Operation.allCases[specific] {
            case .request:
                request(&input, ledger, driving)
            case .storage:
                switch input.choice(3) {
                case 0:
                    let (fillsWrites, fillsSyncs) = (input.flag(), input.flag())
                    storage.fill(writes: fillsWrites, syncs: fillsSyncs)
                    hasFilled = hasFilled || fillsWrites || fillsSyncs
                case 1:
                    storage.stopNextWrite(after: Int(input.integer(UInt16.self)))
                    hasFilled = true
                default:
                    storage.failNext(failures[input.choice(failures.count)], with: errors[input.choice(errors.count)])
                }
            case .settle:
                _ = device.quiesce()
                check(ledger, driving, returnsAll: !hasFilled)
                device.resume()
            case .restore:
                guard restored < restores else { continue }
                guard device.quiesce() == .done else {
                    device.resume()
                    continue
                }
                restored += 1
                check(ledger, driving, returnsAll: !hasFilled)
                let saved = device.capture()
                device.close()
                device = makeDevice()
                do {
                    try device.restore(saved)
                } catch {
                    fatalError("virtio-blk: a state the device saved did not restore: \(error)")
                }
                driving.driver.takeUp(device)
                device.resume()
            }
        }
        _ = device.quiesce()
        check(ledger, driving, returnsAll: !hasFilled)
    }

    static func request(_ input: inout FuzzInput, _ ledger: VirtioLedger, _ driving: VirtioFuzz.Driving) {
        let queue = input.choice(2)
        let type = input.flag() ? types[input.choice(types.count)] : input.integer(UInt32.self)
        let header = AML.bytes(type) + AML.bytes(UInt32(0)) + AML.bytes(sector(&input))
        var body: [UInt8] = []
        switch input.choice(4) {
        case 0: break
        case 1:
            let count = lengths[input.choice(lengths.count)] * VirtioBlock.sectorSize
            body = [UInt8](repeating: input.byte(), count: count)
        case 2:
            for _ in 0...input.choice(4) {
                body += AML.bytes(sector(&input))
                body += AML.bytes(input.flag() ? UInt32(input.byte()) : input.integer(UInt32.self))
                body += AML.bytes(input.flag() ? UInt32(input.byte() & 3) : input.integer(UInt32.self))
            }
        default: body = input.bytes(upTo: 1100)
        }
        let rooms = (0..<input.choice(4)).map { _ -> Int in
            switch input.choice(4) {
            case 0: lengths[input.choice(lengths.count)] * VirtioBlock.sectorSize
            case 1: 1
            case 2: 21
            default: Int(input.integer(UInt16.self)) + 1
            }
        }
        // Where the header is cut in two, or that its end is missing.
        let cut = input.choice(headerCuts)
        let readable = cut < 17 ? [Array(header[..<cut]), Array(header[cut...]) + body] : [Array(header.dropLast())]
        let isPosted = ledger.post(on: queue, readable: readable, writable: rooms, indirect: input.flag()) { rooms in
            guard let last = rooms.last else { return }
            driving.driver.memory.store(unanswered, at: last.address + UInt64(last.length - 1))
        }
        if isPosted { driving.driver.notify(queue) }
    }

    static func sector(_ input: inout FuzzInput) -> UInt64 {
        switch input.choice(3) {
        case 0: UInt64(input.byte())
        case 1: sectors - UInt64(input.byte() % 16)
        default: input.integer(UInt64.self)
        }
    }

    // On a quiesced device: each request came back once, with a status, and with all of its room written or nothing the
    // driver may read.
    static func check(_ ledger: VirtioLedger, _ driving: VirtioFuzz.Driving, returnsAll: Bool) {
        for queue in 0..<2 {
            for (chain, written) in ledger.returned(on: queue) {
                guard written == 0 || written == chain.room else {
                    fatalError("virtio-blk: \(written) bytes of a room of \(chain.room)")
                }
                guard let last = chain.writable.last, let status = driving.driver.read(last).last,
                    status <= VirtioBlock.Status.unsupported
                else { fatalError("virtio-blk: a request came back without a status") }
            }
        }
        guard returnsAll, ledger.isTrusted, ledger.outstanding > 0, let device = driving.device else { return }
        let needsReset = driving.driver.common(0x14, width: 1) & 0x40 != 0
        guard needsReset || !device.deviceLock.withLock({ device.isDriverReady }) else {
            fatalError("virtio-blk: \(ledger.outstanding) requests never came back")
        }
    }

    static var seeds: [FuzzSeed] {
        let specific = Operation.allCases.count
        func program(readOnly: Bool = false) -> VirtioFuzz.Program {
            var program = VirtioFuzz.Program(specific: specific)
            program.program.flag(readOnly)
            program.program.flag(true)
            return program
        }
        func place(_ sector: UInt8, _ program: inout VirtioFuzz.Program) {
            program.program.choice(0, of: 3)
            program.program.byte(sector)
        }
        func request(
            _ program: inout VirtioFuzz.Program, _ type: UInt32, sector: UInt8 = 0, queue: Int = 0, cut: Int = 16,
            indirect: Bool = false, body: (inout VirtioFuzz.Program) -> Void = { $0.program.choice(0, of: 4) },
            rooms: [Int] = [1]
        ) {
            program.specific(Operation.request.rawValue)
            program.program.choice(queue, of: 2)
            program.program.flag(true)
            program.program.choice(types.firstIndex(of: type) ?? 0, of: types.count)
            place(sector, &program)
            body(&program)
            program.program.choice(rooms.count, of: 4)
            for room in rooms {
                program.program.choice(3, of: 4)
                program.program.integer(UInt16(room - 1))
            }
            program.program.choice(cut, of: headerCuts)
            program.program.flag(indirect)
        }
        func data(_ length: Int) -> (inout VirtioFuzz.Program) -> Void {
            return {
                $0.program.choice(1, of: 4)
                $0.program.choice(length, of: lengths.count)
                $0.program.byte(0xA5)
            }
        }
        func segments(_ counts: [UInt8], flags: UInt8) -> (inout VirtioFuzz.Program) -> Void {
            return { program in
                program.program.choice(2, of: 4)
                program.program.choice(counts.count - 1, of: 4)
                for (index, count) in counts.enumerated() {
                    place(UInt8(index) * 32, &program)
                    program.program.flag(true)
                    program.program.byte(count)
                    program.program.flag(true)
                    program.program.byte(flags)
                }
            }
        }

        // Linux's driver: its name, a write and what it reads back, a flush, a discard and zeros, then a restore.
        var linux = program()
        linux.start(sizes: [256, 256], vectors: true)
        request(&linux, VirtioBlock.RequestType.identity, rooms: [20, 1])
        request(&linux, VirtioBlock.RequestType.write, sector: 8, indirect: true, body: data(1))
        linux.specific(Operation.settle.rawValue)
        request(&linux, VirtioBlock.RequestType.read, sector: 8, queue: 1, indirect: true, rooms: [4096, 1])
        request(&linux, VirtioBlock.RequestType.flush)
        request(&linux, VirtioBlock.RequestType.discard, body: segments([32, 16], flags: 0))
        request(&linux, VirtioBlock.RequestType.writeZeroes, body: segments([24], flags: 1))
        linux.specific(Operation.restore.rawValue)
        request(&linux, VirtioBlock.RequestType.write, sector: 1, body: data(3))

        // A volume that fills under a write, has room again, then fails.
        var full = program()
        full.start(sizes: [64, 64])
        full.specific(Operation.storage.rawValue)
        full.program.choice(1, of: 3)
        full.program.integer(UInt16(512))
        request(&full, VirtioBlock.RequestType.write, sector: 4, body: data(1))
        request(&full, VirtioBlock.RequestType.flush)
        full.specific(Operation.settle.rawValue)
        full.specific(Operation.storage.rawValue)
        full.program.choice(2, of: 3)
        full.program.choice(0, of: failures.count)
        full.program.choice(0, of: errors.count)
        request(&full, VirtioBlock.RequestType.read, rooms: [512, 1])

        // A disk the guest may only read, its header in two, and a header without its end.
        var readOnly = program(readOnly: true)
        readOnly.start(sizes: [16, 16])
        request(&readOnly, VirtioBlock.RequestType.read, cut: 7, rooms: [500, 12, 1])
        request(&readOnly, VirtioBlock.RequestType.write, body: data(0))
        request(&readOnly, VirtioBlock.RequestType.discard, body: segments([8], flags: 0))
        request(&readOnly, VirtioBlock.RequestType.read, cut: 17, rooms: [512, 1])

        return [
            FuzzSeed("linux", linux.program.bytes), FuzzSeed("full", full.program.bytes),
            FuzzSeed("read-only", readOnly.program.bytes),
        ]
    }
}
