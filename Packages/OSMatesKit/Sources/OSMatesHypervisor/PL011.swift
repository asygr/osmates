import Foundation
import Synchronization

// The ARM PL011 UART (ARM DDI 0183): the serial console. Output goes to `output`; input waits in a queue.
final class PL011: MMIODevice, Resettable {
    let base: UInt64
    let size = MemoryMap.deviceSize
    // On the vCPU thread that stored the byte: it goes to the console log, which never waits for the file (ADR-0073).
    private let output: @Sendable (UInt8) -> Void
    private let line: @Sendable (Bool) -> Void

    private struct State {
        var input: [UInt8] = []
        var registers: [UInt64: UInt64] = [:]
        var isAsserted = false

        // Output leaves at once, so each byte written raises the transmit interrupt until the driver clears it (3.4.2).
        var rawInterrupts: UInt64 {
            (registers[Register.rawInterrupts] ?? 0) & Interrupt.transmit | (input.isEmpty ? 0 : Interrupt.receive)
        }

        var maskedInterrupts: UInt64 { rawInterrupts & (registers[Register.interruptMask] ?? 0) }
    }

    private let state = Mutex(State())

    init(
        base: UInt64, line: @escaping @Sendable (Bool) -> Void = { _ in }, output: @escaping @Sendable (UInt8) -> Void
    ) {
        self.base = base
        self.line = line
        self.output = output
    }

    // The line follows UARTMISR, changed in the order the state is.
    private func change<Result: Sendable>(_ body: (inout sending State) -> sending Result) -> Result {
        state.withLock { state in
            let result = body(&state)
            let asserts = state.maskedInterrupts != 0
            if asserts != state.isAsserted {
                state.isAsserted = asserts
                line(asserts)
            }
            return result
        }
    }

    func reset() {
        change { state in
            state.input = []
            state.registers = [:]
        }
    }

    struct SavedState: Codable, Equatable, Sendable {
        var input: [UInt8]
        var registers: [UInt64: UInt64]
    }

    func capture() -> DeviceState {
        state.withLock { .uart(SavedState(input: $0.input, registers: $0.registers)) }
    }

    func restore(_ saved: DeviceState) throws {
        guard case .uart(let saved) = saved else { throw DeviceState.mismatch("the UART", saved) }
        guard saved.registers.keys.allSatisfy({ $0 < size }), saved.input.count <= Self.inputLimit else {
            throw DeviceState.invalid("the UART", "has registers outside its block or too much input")
        }
        // The GIC's own state has the line as it was.
        state.withLock { state in
            state = State(input: saved.input, registers: saved.registers)
            state.isAsserted = state.maskedInterrupts != 0
        }
    }

    // Input the host sends the console waits here; nothing sends megabytes of it.
    private static let inputLimit = 1 << 20

    func receive(_ bytes: [UInt8]) {
        change { $0.input.append(contentsOf: bytes) }
    }

    func read(at offset: UInt64, width: Int) -> UInt64 {
        if let identification = PrimeCell.identification(at: offset, peripheral: [0x11, 0x10, 0x14, 0x00]) {
            return identification
        }
        return change { state in
            let hasInput = !state.input.isEmpty
            switch offset {
            case Register.data:
                return hasInput ? UInt64(state.input.removeFirst()) : 0
            case Register.flags:
                // The transmit FIFO is always empty: the console log takes output at once.
                return Flag.transmitEmpty | (hasInput ? 0 : Flag.receiveEmpty)
            case Register.rawInterrupts:
                return state.rawInterrupts
            case Register.maskedInterrupts:
                return state.maskedInterrupts
            default:
                return state.registers[offset] ?? 0
            }
        }
    }

    func write(_ value: UInt64, at offset: UInt64, width: Int) {
        if offset == Register.data { output(UInt8(truncatingIfNeeded: value)) }
        change { state in
            switch offset {
            case Register.data: state.registers[Register.rawInterrupts] = Interrupt.transmit
            case Register.interruptClear:
                if value & Interrupt.transmit != 0 { state.registers[Register.rawInterrupts] = 0 }
            case Register.rawInterrupts, Register.maskedInterrupts: break
            default: state.registers[offset] = value
            }
        }
    }

    private enum Register {
        static let data: UInt64 = 0x000
        static let flags: UInt64 = 0x018
        static let interruptMask: UInt64 = 0x038
        static let rawInterrupts: UInt64 = 0x03C
        static let maskedInterrupts: UInt64 = 0x040
        static let interruptClear: UInt64 = 0x044
    }

    private enum Flag {
        static let receiveEmpty: UInt64 = 1 << 4
        static let transmitEmpty: UInt64 = 1 << 7
    }

    private enum Interrupt {
        static let receive: UInt64 = 1 << 4
        static let transmit: UInt64 = 1 << 5
    }
}
