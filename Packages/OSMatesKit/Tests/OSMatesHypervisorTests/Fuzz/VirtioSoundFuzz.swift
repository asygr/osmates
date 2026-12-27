import Foundation
import OSMatesDomain
import OSMatesTesting
import Synchronization

@testable import OSMatesHypervisor

// `virtio-snd`: control requests, both streams' buffers and the packets of the guest's time, without a sound of the
// Mac's (ADR-0295).
enum VirtioSoundFuzz {
    enum Operation: Int, CaseIterable {
        case request, stream, play, record, pass, restore
    }

    static let codes: [UInt32] = [
        VirtioSound.Request.setParameters, VirtioSound.Request.prepare, VirtioSound.Request.start,
        VirtioSound.Request.stop, VirtioSound.Request.release,
    ]
    static let periods: [UInt32] = [4, 640, 1920, 4096]

    static let target = FuzzTarget(
        name: "virtio-snd", maximumSize: 4096,
        words: [0x100, 0x101, 0x102, 0x103, 0x104, 0x105, 0x200, 1920, 7680, 0xFFFF_FFFF], seeds: seeds
    ) { bytes in
        var input = FuzzInput(bytes)
        let driving = VirtioFuzz.Driving(maximums: [64, 64, 256, 256], offered: 0)
        let sender = driving.driver.interruptSender
        let time = Mutex(Duration.zero)
        let sound = MachineSound(
            settings: .quiet, host: nil, report: { _ in }, now: { time.withLock { $0 } }, perform: { $0() })
        func makeDevice() -> VirtioSound {
            VirtioSound(
                memory: driving.driver.memory, sound: sound, guestClock: { time.withLock { $0 } }, schedules: false,
                interruptLine: sender.line, sendMessage: sender.message)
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
            case .request:
                driving.post(
                    on: VirtioSound.Queue.control, readable: [input.bytes(upTo: 64)],
                    writable: [Int(input.byte()) + 1], indirect: input.flag())
            case .stream:
                // A request of the stream's life, whose parameters are the device's.
                let code = codes[input.choice(codes.count)]
                var request = AML.bytes(code) + AML.bytes(UInt32(input.choice(2)))
                if code == VirtioSound.Request.setParameters {
                    let period = periods[input.choice(periods.count)]
                    request += AML.bytes(period * UInt32(input.choice(4) + 1)) + AML.bytes(period)
                    request += AML.bytes(UInt32(0))
                    request += [UInt8(input.choice(2) + 1), VirtioSound.format, UInt8(input.choice(7) + 1), 0]
                }
                driving.post(
                    on: VirtioSound.Queue.control, readable: [request], writable: [4], indirect: input.flag())
            case .play:
                let frames = [UInt8](repeating: input.byte(), count: Int(periods[input.choice(periods.count)]))
                driving.post(
                    on: VirtioSound.Queue.transmit, readable: [AML.bytes(UInt32(0)), frames],
                    writable: [Int(input.byte() % 16) + 1], indirect: input.flag())
            case .record:
                driving.post(
                    on: VirtioSound.Queue.receive, readable: [AML.bytes(UInt32(1))],
                    writable: [Int(periods[input.choice(periods.count)]), 8], indirect: input.flag())
            case .pass:
                time.withLock { $0 += .milliseconds(Int(input.byte())) }
                device.service()
            case .restore:
                restore(&device, makeDevice(), driving)
            }
        }
    }

    // A buffer whose descriptors the guest changed after the device took it is refused (ADR-0103 point 9), so a state
    // restores whenever the rings still describe what it holds.
    static func restore(_ device: inout VirtioSound, _ restored: VirtioSound, _ driving: VirtioFuzz.Driving) {
        device.quiesce()
        let saved = device.capture()
        do {
            try restored.restore(saved)
        } catch {
            guard case .sound(let state) = saved, state.streams.contains(where: { !$0.transfers.isEmpty }) else {
                fatalError("virtio-snd: a state the device saved did not restore: \(error)")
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
        func stream(_ program: inout VirtioFuzz.Program, _ code: Int, _ index: Int) {
            program.specific(Operation.stream.rawValue)
            program.program.choice(code, of: codes.count)
            program.program.choice(index, of: 2)
            if code == 0 {
                program.program.choice(2, of: periods.count)
                program.program.choice(3, of: 4)
                program.program.choice(1, of: 2)
                program.program.choice(6, of: 7)
            }
            program.program.flag(false)
        }
        // Linux's driver: the streams' information, then a stream each way from its parameters to its release.
        var linux = VirtioFuzz.Program(specific: specific)
        linux.start(sizes: [64, 64, 256, 256], vectors: true)
        for code: UInt32 in [0x100, 0x200] {
            linux.specific(Operation.request.rawValue)
            linux.program.bytes([code, 0, 2, 32].flatMap { AML.bytes($0) })
            linux.program.byte(67)
            linux.program.flag(false)
        }
        for index in 0..<2 {
            stream(&linux, 0, index)
            stream(&linux, 1, index)
        }
        for _ in 0..<2 {
            linux.specific(Operation.play.rawValue)
            linux.program.byte(7)
            linux.program.choice(2, of: periods.count)
            linux.program.byte(7)
            linux.program.flag(false)
            linux.specific(Operation.record.rawValue)
            linux.program.choice(2, of: periods.count)
            linux.program.flag(true)
        }
        for index in 0..<2 { stream(&linux, 2, index) }
        for _ in 0..<2 {
            linux.specific(Operation.pass.rawValue)
            linux.program.byte(12)
        }
        linux.specific(Operation.restore.rawValue)
        for index in 0..<2 {
            stream(&linux, 3, index)
            stream(&linux, 4, index)
        }
        return [FuzzSeed("linux", linux.program.bytes)]
    }
}
