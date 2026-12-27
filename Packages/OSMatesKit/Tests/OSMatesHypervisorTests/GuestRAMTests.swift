import Darwin
import Foundation
import Synchronization
import Testing

@testable import OSMatesHypervisor

// ADR-0294: a block the guest no longer uses is replaced by an untouched one at the same addresses.
@Suite(.timeLimit(.minutes(1))) struct GuestRAMTests {
    enum Step: Equatable, Sendable {
        case allocate(Int)
        case deallocate(Int)
        case map(UInt64, Int)
        case unmap(UInt64, Int)
        case remap(Int)
    }

    // The framework's calls on the test's own memory, with the remap as it is, and one of them failing when told.
    final class Framework: Sendable {
        enum Failing: CaseIterable, Sendable {
            case allocate, unmap, remap, map
        }

        let steps = Mutex<[Step]>([])
        // The call that fails once, and how many of its kind pass first.
        let failing = Mutex<Failing?>(nil)
        let whileOut = Mutex<(@Sendable () -> Void)?>(nil)

        private func take(_ call: Failing, _ step: Step) throws {
            steps.withLock { $0.append(step) }
            let fails = failing.withLock { failing in
                guard failing == call else { return false }
                failing = nil
                return true
            }
            if fails { throw HypervisorError.call("\(call)", -1) }
        }

        var calls: GuestRAM.Calls {
            GuestRAM.Calls(
                allocate: { size in
                    try self.take(.allocate, .allocate(size))
                    var address: mach_vm_address_t = 0
                    guard mach_vm_allocate(mach_task_self_, &address, mach_vm_size_t(size), VM_FLAGS_ANYWHERE) == 0,
                        let pointer = UnsafeMutableRawPointer(bitPattern: UInt(address))
                    else { throw HypervisorError.call("mach_vm_allocate", -1) }
                    return pointer
                },
                deallocate: { pointer, size in
                    self.steps.withLock { $0.append(.deallocate(size)) }
                    mach_vm_deallocate(
                        mach_task_self_, mach_vm_address_t(UInt(bitPattern: pointer)), mach_vm_size_t(size))
                },
                map: { _, guest, size in try self.take(.map, .map(guest, size)) },
                unmap: { guest, size in
                    try self.take(.unmap, .unmap(guest, size))
                    self.whileOut.withLock { $0 }?()
                },
                remap: { source, target, size in
                    try self.take(.remap, .remap(size))
                    try GuestRAM.remap(source, target, size)
                })
        }

        func takeSteps() -> [Step] {
            steps.withLock { steps in
                defer { steps = [] }
                return steps
            }
        }
    }

    static let block = Int(GuestRAM.block)
    let framework = Framework()
    let ram: GuestRAM

    init() throws {
        ram = try GuestRAM(base: MemoryMap.ram, size: 4 * GuestRAM.block, calls: framework.calls)
        _ = framework.takeSteps()
    }

    func address(_ block: Int) -> UInt64 { MemoryMap.ram + UInt64(block) * GuestRAM.block }

    func fill() {
        for block in 0..<4 {
            memset(ram.memory.pointer + block * Self.block, Int32(0x11 * (block + 1)), Self.block)
        }
    }

    func isFilled(_ block: Int, with byte: UInt8) -> Bool {
        UnsafeRawBufferPointer(start: ram.memory.pointer + block * Self.block, count: Self.block)
            .allSatisfy { $0 == byte }
    }

    // The new block comes first, so that running out of memory changes nothing.
    @Test func replacesABlockAtItsAddress() throws {
        fill()
        #expect(try ram.giveBack(blockAt: address(1)) == .returned)
        #expect(
            framework.takeSteps() == [
                .allocate(Self.block), .unmap(address(1), Self.block), .remap(Self.block),
                .map(address(1), Self.block), .deallocate(Self.block),
            ])
        #expect(MemoryImage.touchedPages(of: ram.memory, in: Self.block..<2 * Self.block).allSatisfy { !$0 })
        #expect(isFilled(1, with: 0))
        #expect(isFilled(0, with: 0x11) && isFilled(2, with: 0x33), "the blocks beside it")
        memset(ram.memory.pointer + Self.block, 0x55, Self.block)
        #expect(isFilled(1, with: 0x55))
    }

    @Test func leavesWhatIsNoWholeBlockOfUsedMemory() throws {
        ram.memory.store(UInt64(1), at: address(0))
        for address in [
            address(0) + 0x4000, address(4), address(3) + 1, 0, UInt64.max / GuestRAM.block * GuestRAM.block,
        ] {
            #expect(try ram.giveBack(blockAt: address) == .nothing)
        }
        #expect(try ram.giveBack(blockAt: address(2)) == .nothing, "never touched")
        #expect(framework.takeSteps() == [])
    }

    @Test(arguments: [Framework.Failing.allocate, .unmap, .remap])
    func aRefusalKeepsTheBlock(_ call: Framework.Failing) throws {
        fill()
        framework.failing.withLock { $0 = call }
        guard case .refused = try ram.giveBack(blockAt: address(1)) else {
            Issue.record("no refusal")
            return
        }
        #expect(isFilled(1, with: 0x22))
        let steps = framework.takeSteps()
        #expect(
            steps.contains(.unmap(address(1), Self.block)) == steps.contains(.map(address(1), Self.block))
                || call == .unmap, "\(steps)")
        #expect(steps.contains(.deallocate(Self.block)) == (call != .allocate), "\(steps)")
        #expect(try ram.giveBack(blockAt: address(1)) == .returned)
    }

    @Test func throwsWhenTheGuestLosesTheBlock() {
        fill()
        framework.failing.withLock { $0 = .map }
        #expect(throws: HypervisorError.self) { try ram.giveBack(blockAt: address(1)) }
    }

    // A vCPU that aborts in RAM waits until the new block is there.
    @Test func anAbortWaitsForTheReplacement() throws {
        fill()
        #expect(ram.settledReplacements(at: address(0)) == 0)
        #expect(ram.settledReplacements(at: address(4)) == nil)
        #expect(ram.settledReplacements(at: address(0) - 1) == nil)
        let settled = Mutex<UInt64?>(nil)
        let (asked, answered) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        let early = Mutex(false)
        framework.whileOut.withLock {
            $0 = {
                Thread.detachNewThread { [ram] in
                    asked.signal()
                    let count = ram.settledReplacements(at: MemoryMap.ram)
                    settled.withLock { $0 = count }
                    answered.signal()
                }
                asked.wait()
                early.withLock { $0 = answered.wait(timeout: .now() + 0.05) == .success }
            }
        }
        #expect(try ram.giveBack(blockAt: address(1)) == .returned)
        #expect(answered.wait(timeout: .now() + 10) == .success)
        #expect(!early.withLock { $0 }, "it answered while the block was out")
        #expect(settled.withLock { $0 } == 1)
    }

    // Raw pointers into the block and its neighbours, as a disk's and the network's threads hold them.
    @Test func hostThreadsUseTheBlockMeanwhile() throws {
        fill()
        let ended = Atomic(false)
        let wrong = Atomic(0)
        let threads = DispatchGroup()
        for thread in 0..<3 {
            let done = DispatchSemaphore(value: 0)
            threads.enter()
            Thread.detachNewThread { [memory = ram.memory] in
                var turn: UInt64 = 0
                while !ended.load(ordering: .relaxed) {
                    turn += 1
                    let offset = UInt64(thread * 8) + turn &* 4096 % GuestRAM.block
                    memory.store(turn, at: MemoryMap.ram + GuestRAM.block + offset)
                    let read = memory.load(UInt64.self, at: MemoryMap.ram + GuestRAM.block + offset)
                    let beside = memory.load(UInt64.self, at: MemoryMap.ram + offset)
                    if read != turn && read != 0 || beside != 0x1111_1111_1111_1111 {
                        wrong.add(1, ordering: .relaxed)
                    }
                    if turn == 1 { done.signal() }
                }
                threads.leave()
            }
            done.wait()
        }
        var returned = 0
        for _ in 0..<2000 where try ram.giveBack(blockAt: address(1)) == .returned { returned += 1 }
        ended.store(true, ordering: .relaxed)
        #expect(threads.wait(timeout: .now() + 10) == .success)
        #expect(returned > 0)
        #expect(wrong.load(ordering: .relaxed) == 0)
        #expect(isFilled(0, with: 0x11) && isFilled(2, with: 0x33) && isFilled(3, with: 0x44))
    }

    // ADR-0064: a returned block takes no room in a save and restores as zeros.
    @Test func aSaveLeavesTheBlockOut() throws {
        fill()
        let folder = FileManager.default.temporaryDirectory.appending(path: "osmates-ram-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "memory.bin")
        #expect(try MemoryImage.write(ram.memory, to: file) == 4 * Self.block)
        #expect(try ram.giveBack(blockAt: address(1)) == .returned)
        #expect(try MemoryImage.write(ram.memory, to: file) == 3 * Self.block)
        #expect(MemoryImage.touchedPages(of: ram.memory, in: Self.block..<2 * Self.block).allSatisfy { !$0 })

        let restored = try GuestRAM(base: MemoryMap.ram, size: 4 * GuestRAM.block, calls: framework.calls)
        #expect(try MemoryImage.read(from: file, into: restored.memory) == 3 * Self.block)
        #expect(memcmp(restored.memory.pointer, ram.memory.pointer, 4 * Self.block) == 0)
    }

    @Test func aFaultWithoutAReplacementEnds() {
        var aborts = MemoryAborts()
        let replaced = (1...1000).map { aborts.runsAgain(after: $0) }
        #expect(!replaced.contains(false))
        let repeated = (0..<MemoryAborts.limit).map { _ in aborts.runsAgain(after: 1000) }
        #expect(repeated.firstIndex(of: false) == MemoryAborts.limit - 1)
        let next = aborts.runsAgain(after: 1001)
        #expect(next)
    }

    // As vCPUs reported them: a plain load, a pair, a fetch, a table walk, and a store whose page's access flag was
    // clear; a permission fault. Then an external abort, an alignment fault, an HVC and an abort taken from EL1.
    @Test func tellsAnAbortOfAMissingBlock() {
        for syndrome in [0x93C2_8007, 0x9200_0007, 0x8200_0007, 0x9200_0087, 0x9200_0006, 0x9200_004B, 0x93C2_800F]
            as [UInt64]
        {
            #expect(VirtualCPU.isMemoryAbort(syndrome), "\(String(syndrome, radix: 16))")
        }
        for syndrome in [0x9200_0010, 0x9200_0021, 0x5A00_0000, 0x9600_0007] as [UInt64] {
            #expect(!VirtualCPU.isMemoryAbort(syndrome), "\(String(syndrome, radix: 16))")
        }
    }
}
