import Darwin
import Hypervisor
import Synchronization

// From hv_vm_allocate, whose pages the worker's footprint counts once however the host and the guest share them
// (ADR-0097). A block the guest no longer uses goes back to the Mac by taking a new, untouched one in its place, at the
// same guest and host addresses (ADR-0294).
final class GuestRAM: Sendable {
    // Whole blocks only: a guest that gave back single pages could split its memory into a VM region for each.
    static let block: UInt64 = 2 << 20

    enum GivenBack: Equatable, Sendable {
        case returned
        // Outside RAM, not a whole block, or memory the Mac never gave.
        case nothing
        // The block is as it was.
        case refused(String)
    }

    let memory: GuestMemory
    private let calls: Calls
    // Held while a block is out of the guest's address space; counts the replacements.
    private let replacements = Mutex<UInt64>(0)

    init(base: UInt64, size: UInt64, calls: Calls = .framework) throws {
        self.calls = calls
        memory = GuestMemory(base: base, size: size, pointer: try calls.allocate(Int(size)))
    }

    func map() throws {
        try calls.map(memory.pointer, memory.base, Int(memory.size))
    }

    // Throws when the guest lost the block, which ends the machine. A host thread that uses the block meanwhile finds
    // the old memory or the new, as the remap takes the old one's place in one step.
    func giveBack(blockAt address: UInt64) throws -> GivenBack {
        let size = Int(Self.block)
        guard address % Self.block == 0, let host = memory.host(address, count: size) else { return .nothing }
        let offset = Int(address - memory.base)
        guard MemoryImage.touchedPages(of: memory, in: offset..<offset + size).contains(true) else { return .nothing }
        let fresh: UnsafeMutableRawPointer
        do {
            fresh = try calls.allocate(size)
        } catch {
            return .refused(String(describing: error))
        }
        // Its first address only: the pages stay with the block.
        defer { calls.deallocate(fresh, size) }
        return try replacements.withLock { count in
            count += 1
            do {
                try calls.unmap(address, size)
            } catch {
                return .refused(String(describing: error))
            }
            do {
                try calls.remap(fresh, host, size)
            } catch {
                try calls.map(host, address, size)
                return .refused(String(describing: error))
            }
            try calls.map(host, address, size)
            return .returned
        }
    }

    // Returns once no block is out, with the count of replacements so far; nil outside RAM.
    func settledReplacements(at address: UInt64) -> UInt64? {
        memory.host(address, count: 1) == nil ? nil : replacements.withLock { $0 }
    }

    // After the machine's end destroyed the VM. The one call frees the replaced blocks too.
    deinit {
        calls.deallocate(memory.pointer, Int(memory.size))
    }
}

extension GuestRAM {
    // Tests replace them.
    struct Calls: Sendable {
        var allocate: @Sendable (_ size: Int) throws -> UnsafeMutableRawPointer
        var deallocate: @Sendable (_ pointer: UnsafeMutableRawPointer, _ size: Int) -> Void
        var map: @Sendable (_ host: UnsafeMutableRawPointer, _ guest: UInt64, _ size: Int) throws -> Void
        var unmap: @Sendable (_ guest: UInt64, _ size: Int) throws -> Void
        var remap:
            @Sendable (_ source: UnsafeMutableRawPointer, _ target: UnsafeMutableRawPointer, _ size: Int)
                throws -> Void

        static let framework = Calls(
            allocate: { size in
                var pointer: UnsafeMutableRawPointer?
                try check(hv_vm_allocate(&pointer, size, hv_allocate_flags_t(HV_ALLOCATE_DEFAULT)), "hv_vm_allocate")
                guard let pointer else {
                    throw HypervisorError.call("hv_vm_allocate", hv_return_t(truncatingIfNeeded: HV_ERROR))
                }
                return pointer
            },
            deallocate: { pointer, size in _ = hv_vm_deallocate(pointer, size) },
            map: { host, guest, size in
                try check(
                    hv_vm_map(
                        host, guest, size, hv_memory_flags_t(HV_MEMORY_READ | HV_MEMORY_WRITE | HV_MEMORY_EXEC)),
                    "hv_vm_map")
            },
            unmap: { guest, size in try check(hv_vm_unmap(guest, size), "hv_vm_unmap") },
            remap: GuestRAM.remap)
    }

    // Shares `source`'s pages at `target`, over what is mapped there.
    @Sendable static func remap(
        _ source: UnsafeMutableRawPointer, _ target: UnsafeMutableRawPointer, _ size: Int
    ) throws {
        var address = mach_vm_address_t(UInt(bitPattern: target))
        var (current, maximum): (vm_prot_t, vm_prot_t) = (0, 0)
        try check(
            mach_vm_remap(
                mach_task_self_, &address, mach_vm_size_t(size), 0, VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE,
                mach_task_self_, mach_vm_address_t(UInt(bitPattern: source)), 0, &current, &maximum, VM_INHERIT_NONE),
            "mach_vm_remap")
    }
}

// What a vCPU does about aborts in RAM. Each one after a replacement is that replacement's; many without one between
// them are a fault that would never end.
struct MemoryAborts {
    static let limit = 100
    private var replacements: UInt64?
    private var repeats = 0

    mutating func runsAgain(after replacements: UInt64) -> Bool {
        repeats = self.replacements == replacements ? repeats + 1 : 0
        self.replacements = replacements
        return repeats < Self.limit
    }
}
