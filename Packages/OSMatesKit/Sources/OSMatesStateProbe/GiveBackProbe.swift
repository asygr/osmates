import Darwin
import Foundation
import Hypervisor
import Synchronization

@testable import OSMatesHypervisor

// Replaces blocks of RAM while two vCPUs, host threads and the kernel's file reads use them (ADR-0294).
struct GiveBackProbe {
    struct Report: Codable {
        var returned = 0
        // vCPU aborts that waited for a block.
        var waits = 0
        var guestRounds: [UInt64] = []
        var hostRounds = 0
        var fileReads = 0
        // Values that were neither the last written nor zero, by the host's threads.
        var wrong = 0
        var canariesHold = false
        var pagesLeft = 0
        var failure: String?
        var passed = false
    }

    static let seconds = 5.0
    // The guest's blocks, then the one files are read into; the canaries are the blocks beside them.
    static let first = 4
    static let guestBlocks = 8
    static var fileBlock: Int { first + guestBlocks }
    static var canaries: [Int] { [first - 1, fileBlock + 1] }
    static let canary: UInt8 = 0xC5
    static let fileByte: UInt8 = 0x5A
    static let fileSize = 256 << 10
    // Each 128 bytes hold 32 of each vCPU's, then 16 of each host thread's.
    static let hostThreads = 2

    static let table: UInt64 = GuestProgram.code + 0x4000

    static func run(_ folder: URL) -> Bool {
        var report = Report()
        defer { emit(report) }
        let machine: ProbeMachine
        do {
            machine = try ProbeMachine(resets: 0)
        } catch {
            report.failure = "cannot create the machine: \(error)"
            return false
        }
        defer { machine.finish() }
        do {
            try measure(machine, folder, &report)
        } catch {
            report.failure = String(describing: error)
        }
        report.failure = report.failure ?? machine.failureReason
        if let slot = machine.device.reports.first(where: { $0.exception != nil }), let value = slot.exception {
            report.failure = report.failure ?? "the guest read or took \(ProcessorIdentity.hex(value))"
        }
        report.passed =
            report.failure == nil && report.returned > 0 && report.waits > 0
            && report.guestRounds.count == ProbeMachine.cpuCount && report.guestRounds.allSatisfy { $0 > 0 }
            && report.hostRounds > 0 && report.fileReads > 0 && report.wrong == 0 && report.canariesHold
            && report.pagesLeft == 0
        return report.passed
    }

    static func measure(_ machine: ProbeMachine, _ folder: URL, _ report: inout Report) throws {
        let block = Int(GuestRAM.block)
        let ram = machine.ram
        for index in canaries { memset(ram.pointer + index * block, Int32(canary), block) }
        writeGuest(ram)
        for cpu in machine.cpus {
            _ = cpu.powerOn(entry: GuestProgram.code, context: 0, generation: machine.resets)
            guard waitUntil(seconds: 5, { cpu.isPoweredOn }) else {
                throw ResetProbe.Failure(description: "vCPU \(cpu.index) did not power on")
            }
            try cpu.perform { try setRegisters(of: cpu) }
        }

        let file = folder.appending(path: "give-back.bin")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: fileByte, count: fileSize).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let descriptor = open(file.path, O_RDONLY)
        guard descriptor >= 0, fcntl(descriptor, F_NOCACHE, 1) != -1 else {
            throw ResetProbe.Failure(description: "cannot open \(file.path)")
        }
        defer { close(descriptor) }

        let host = HostUse()
        let threads = DispatchGroup()
        for thread in 0..<hostThreads {
            threads.enter()
            Thread.detachNewThread {
                host.touch(ram, thread: thread)
                threads.leave()
            }
        }
        threads.enter()
        Thread.detachNewThread {
            host.read(descriptor, into: ram.pointer + fileBlock * block)
            threads.leave()
        }
        machine.release()
        let blocks = first...fileBlock
        let deadline = Date.now.addingTimeInterval(seconds)
        var failure: (any Error)?
        while Date.now < deadline, machine.failureReason == nil, failure == nil {
            for index in blocks {
                do {
                    switch try machine.guestRAM.giveBack(blockAt: ram.base + UInt64(index * block)) {
                    case .returned: report.returned += 1
                    case .nothing: break
                    case .refused(let reason): throw ResetProbe.Failure(description: reason)
                    }
                } catch {
                    failure = failure ?? error
                }
            }
        }
        machine.hold()
        host.ended.store(true, ordering: .relaxed)
        threads.wait()
        if let failure { throw failure }

        report.waits = machine.waits.load(ordering: .relaxed)
        report.guestRounds = machine.device.reports.map(\.virtualCount)
        report.hostRounds = host.rounds.load(ordering: .relaxed)
        report.fileReads = host.reads.load(ordering: .relaxed)
        report.wrong = host.wrong.load(ordering: .relaxed)
        report.canariesHold = canaries.allSatisfy { index in
            UnsafeRawBufferPointer(start: ram.pointer + index * block, count: block).allSatisfy { $0 == canary }
        }
        for index in blocks { _ = try machine.guestRAM.giveBack(blockAt: ram.base + UInt64(index * block)) }
        report.pagesLeft =
            MemoryImage.touchedPages(of: ram, in: first * block..<(fileBlock + 1) * block).filter(\.self).count
    }

    final class HostUse: Sendable {
        let ended = Atomic(false)
        let rounds = Atomic(0)
        let reads = Atomic(0)
        let wrong = Atomic(0)

        func touch(_ ram: GuestMemory, thread: Int) {
            let start = ram.base + UInt64(GiveBackProbe.first) * GuestRAM.block + 64 + UInt64(thread * 16)
            var (turn, offset): (UInt64, UInt64) = (0, 0)
            while !ended.load(ordering: .relaxed) {
                turn += 1
                offset = (offset + 0x4080) & GiveBackProbe.offsetMask
                ram.store(turn, at: start + offset)
                let read = ram.load(UInt64.self, at: start + offset)
                if read != turn, read != 0 { wrong.add(1, ordering: .relaxed) }
                rounds.add(1, ordering: .relaxed)
            }
        }

        func read(_ descriptor: Int32, into target: UnsafeMutableRawPointer) {
            while !ended.load(ordering: .relaxed) {
                guard pread(descriptor, target, GiveBackProbe.fileSize, 0) == GiveBackProbe.fileSize else {
                    wrong.add(1, ordering: .relaxed)
                    return
                }
                let bytes = UnsafeRawBufferPointer(start: target, count: GiveBackProbe.fileSize)
                if !bytes.allSatisfy({ $0 == GiveBackProbe.fileByte || $0 == 0 }) {
                    wrong.add(1, ordering: .relaxed)
                }
                reads.add(1, ordering: .relaxed)
            }
        }
    }

    // MARK: - The guest

    // 128-byte steps over the guest's blocks.
    static let offsetMask = UInt64(guestBlocks) * GuestRAM.block - 128

    // Each round writes a pair, reads it back and adds to the value after it, none of which has a syndrome that tells
    // the access. X1 is the round; a pair that is neither it nor zero goes to the device as an exception does.
    static var instructions: [UInt32] {
        [
            // loop:
            A64.addX(1, 1, immediate: 1),
            A64.andX(5, 5, 6),
            A64.addX(2, 0, 5),
            A64.addX(5, 5, 7),
            A64.storePair(1, 1, 2),
            A64.loadPair(3, 4, 2),
            A64.branchIfZero(3, by: 3),
            A64.compareX(3, 1),
            A64.branch(.notEqual, by: 11),
            A64.branchIfZero(4, by: 3),
            A64.compareX(4, 1),
            A64.branch(.notEqual, by: 8),
            A64.addX(2, 2, immediate: 16),
            A64.atomicAdd(1, 9, 2),
            A64.andX(9, 1, 11),
            A64.branchIfNotZero(9, by: -15),
            A64.storeX(1, 10, GuestProgram.Report.virtualCount.rawValue),
            A64.branch(by: -17),
            A64.waitForInterrupt,
            // wrong:
            A64.storeX(3, 10, GuestProgram.Report.exception.rawValue),
            A64.waitForInterrupt,
            A64.branch(by: -1),
        ]
    }

    static func writeGuest(_ ram: GuestMemory) {
        for (index, word) in instructions.enumerated() {
            ram.store(word, at: GuestProgram.code + UInt64(index * 4))
        }
        for (index, word) in GuestProgram.vectorTable.enumerated() {
            ram.store(word, at: GuestProgram.vectors + UInt64(index * 4))
        }
        // Level 1 blocks of 1 GiB: the device's as Device-nGnRnE, never executed, and RAM as normal, cached and shared.
        ram.store(UInt64(0x0060_0000_0000_0405), at: table)
        ram.store(UInt64(0x4000_0000 | 0x701), at: table + 8)
    }

    // On the vCPU's thread, before it enters the guest: atomics need the MMU's normal memory.
    static func setRegisters(of cpu: VirtualCPU) throws {
        let index = UInt64(cpu.index)
        var control: UInt64 = 0
        try check(hv_vcpu_get_sys_reg(cpu.handle, HV_SYS_REG_SCTLR_EL1, &control), "hv_vcpu_get_sys_reg")
        // TCR_EL1: 39 bits by TTBR0 in 4 KiB pages, walked cached and shared, no TTBR1, 40-bit addresses.
        for (register, value) in [
            (HV_SYS_REG_MAIR_EL1, 0x00FF), (HV_SYS_REG_TCR_EL1, 25 | 0x3500 | 1 << 23 | 2 << 32),
            (HV_SYS_REG_TTBR0_EL1, table), (HV_SYS_REG_VBAR_EL1, GuestProgram.vectors),
            (HV_SYS_REG_SCTLR_EL1, control | 1 | 1 << 2 | 1 << 12),
        ] as [(hv_sys_reg_t, UInt64)] {
            try check(hv_vcpu_set_sys_reg(cpu.handle, register, value), "hv_vcpu_set_sys_reg")
        }
        for (register, value) in [
            (HV_REG_X0, MemoryMap.ram + UInt64(first) * GuestRAM.block + index * 32), (HV_REG_X1, 0),
            (HV_REG_X5, index * 0x10_0000), (HV_REG_X6, offsetMask), (HV_REG_X7, 0x4080),
            (HV_REG_X10, GuestProgram.device + index * GuestProgram.slotSize), (HV_REG_X11, 0xFFFF),
        ] as [(hv_reg_t, UInt64)] {
            try check(hv_vcpu_set_reg(cpu.handle, register, value), "hv_vcpu_set_reg")
        }
    }
}

extension A64 {
    static func addX(_ target: UInt32, _ first: UInt32, immediate: UInt32) -> UInt32 {
        0x9100_0000 | immediate << 10 | first << 5 | target
    }

    static func addX(_ target: UInt32, _ first: UInt32, _ second: UInt32) -> UInt32 {
        0x8B00_0000 | second << 16 | first << 5 | target
    }

    static func andX(_ target: UInt32, _ first: UInt32, _ second: UInt32) -> UInt32 {
        0x8A00_0000 | second << 16 | first << 5 | target
    }

    static func storePair(_ first: UInt32, _ second: UInt32, _ base: UInt32) -> UInt32 {
        0xA900_0000 | second << 10 | base << 5 | first
    }

    static func loadPair(_ first: UInt32, _ second: UInt32, _ base: UInt32) -> UInt32 {
        0xA940_0000 | second << 10 | base << 5 | first
    }

    // LDADD.
    static func atomicAdd(_ value: UInt32, _ old: UInt32, _ base: UInt32) -> UInt32 {
        0xF820_0000 | value << 16 | base << 5 | old
    }

    static func branchIfZero(_ register: UInt32, by instructions: Int32) -> UInt32 {
        0xB400_0000 | (UInt32(bitPattern: instructions) & 0x7_FFFF) << 5 | register
    }

    static func branchIfNotZero(_ register: UInt32, by instructions: Int32) -> UInt32 {
        0xB500_0000 | (UInt32(bitPattern: instructions) & 0x7_FFFF) << 5 | register
    }
}
