import Foundation
import OSMatesDomain
import OSMatesTesting
import Synchronization

@testable import OSMatesHypervisor

// `virtio-media`: commands, V4L2's ioctls and the event queue, with made-up frames and no camera of the Mac's
// (ADR-0296).
enum VirtioMediaFuzz {
    enum Operation: Int, CaseIterable {
        case command, open, ioctl, buffer, events, pass, frame, restore
    }

    final class Source: CameraFrameSource, Sendable {
        let state = Mutex((isOpen: false, frame: Data([0xFF, 0xD8, 0xFF, 0xD9])))

        func streamStarted(_ stream: CameraStream, reading: Bool) {
            state.withLock {
                guard !$0.isOpen else { fatalError("virtio-media: a stream started twice") }
                $0.isOpen = true
            }
        }

        func streamStopped() {
            state.withLock {
                guard $0.isOpen else { fatalError("virtio-media: a stream ended twice") }
                $0.isOpen = false
            }
        }

        func frame() -> Data? { state.withLock { $0.frame.isEmpty ? nil : $0.frame } }
    }

    // The work the device asks for later; a step of time runs what is due.
    final class Clock: Sendable {
        let state = Mutex((now: Duration.zero, wakes: [(Duration, @Sendable () -> Void)]()))

        func after(_ delay: Duration, _ work: @escaping @Sendable () -> Void) {
            state.withLock { $0.wakes.append(($0.now + delay, work)) }
        }

        func pass(_ time: Duration) {
            let due = state.withLock { state in
                state.now += time
                let due = state.wakes.filter { $0.0 <= state.now }.map(\.1)
                state.wakes.removeAll { $0.0 <= state.now }
                return due
            }
            for work in due { work() }
        }
    }

    static let frames = [0, 1, 4096, 640 * 480 * 2, 640 * 480 * 2 + 1, 1920 * 1080 * 2 + 1]
    static let nowhere = HostVisibleRegion.AddressSpace(map: { _, _, _ in }, unmap: { _, _ in })

    static let target = FuzzTarget(
        name: "virtio-media", maximumSize: 4096,
        words: [
            1, 2, 3, 4, 5, 8, 640, 480, 1280, 1920, 0x4750_4A4D, 0x8000_0000, UInt64(V4L2LensControl.identifier),
            UInt64(VirtioMedia.bufferRoom), 0xFFFF_FFFF,
        ], seeds: seeds
    ) { bytes in
        var input = FuzzInput(bytes)
        let driving = VirtioFuzz.Driving(maximums: VirtioMedia.queueSizes, offered: 0)
        let sender = driving.driver.interruptSender
        let clock = Clock()
        func makeDevice() -> (VirtioMedia, Source) {
            let source = Source()
            do {
                let device = try VirtioMedia(
                    memory: driving.driver.memory, source: source, window: MemoryMap.pciMemoryWindow, space: nowhere,
                    now: { clock.state.withLock { $0.now } }, after: { clock.after($0, $1) },
                    interruptLine: sender.line, sendMessage: sender.message)
                return (device, source)
            } catch {
                fatalError("virtio-media: no device: \(error)")
            }
        }
        var (device, source) = makeDevice()
        driving.driver.attach(device)
        defer { device.stop() }
        func ask(_ request: [UInt8], room: Int, indirect: Bool) {
            driving.post(on: VirtioMedia.Queue.command, readable: [request], writable: [room], indirect: indirect)
        }
        while !input.isExhausted {
            let (common, specific) = VirtioFuzz.pick(&input, specific: Operation.allCases.count)
            if let common {
                driving.step(common, &input)
                continue
            }
            switch Operation.allCases[specific] {
            case .command:
                ask(input.bytes(upTo: 512), room: Int(input.byte()) + 1, indirect: input.flag())
            case .open:
                ask([1, 0].flatMap { AML.bytes(UInt32($0)) }, room: 16, indirect: input.flag())
            case .ioctl:
                // A structure of the right size, whose first fields are the input's.
                let requests = V4L2.Request.allCases
                let request = requests[input.choice(requests.count)]
                var payload = V4L2Payload(size: request.size)
                let session = UInt32(input.byte())
                for (index, byte) in input.bytes(upTo: min(request.size, 72)).enumerated() {
                    payload.bytes[index] = byte
                }
                ask(
                    [3, 0, session, request.rawValue].flatMap { AML.bytes($0) } + payload.bytes, room: 8 + request.size,
                    indirect: input.flag())
            case .buffer:
                var payload = V4L2Payload(size: V4L2.bufferSize)
                let session = UInt32(input.byte())
                payload[0] = UInt32(input.choice(VirtioMedia.mostBuffers + 1))
                payload[4] = V4L2.capture
                payload[60] = V4L2.mapped
                ask(
                    [3, 0, session, V4L2.Request.queueBuffer.rawValue].flatMap { AML.bytes($0) } + payload.bytes,
                    room: 96, indirect: input.flag())
            case .events:
                for _ in 0...input.choice(8) {
                    let room = input.flag() ? VirtioMedia.bufferEventSize : Int(input.integer(UInt16.self) % 1024) + 1
                    driving.post(on: VirtioMedia.Queue.event, readable: [], writable: [room], indirect: false)
                }
            case .pass:
                clock.pass(.milliseconds(Int(input.byte())))
            case .frame:
                let count = frames[input.choice(frames.count)]
                source.state.withLock { $0.frame = Data(repeating: 7, count: count) }
            case .restore:
                (device, source) = restore(device, source, makeDevice(), driving)
            }
        }
    }

    // As `VirtioSoundFuzz.restore`: only a state whose event buffers the guest changed may be refused.
    static func restore(
        _ device: VirtioMedia, _ source: Source, _ other: (device: VirtioMedia, source: Source),
        _ driving: VirtioFuzz.Driving
    ) -> (VirtioMedia, Source) {
        device.quiesce()
        let saved = device.capture()
        do {
            try other.device.restore(saved)
        } catch {
            guard case .media(let state) = saved, !state.eventHeads.isEmpty else {
                fatalError("virtio-media: a state the device saved did not restore: \(error)")
            }
            other.device.stop()
            device.resume()
            return (device, source)
        }
        guard other.device.capture() == saved else { fatalError("virtio-media: a state that did not come back") }
        device.stop()
        driving.driver.takeUp(other.device)
        other.device.resume()
        return other
    }

    static var seeds: [FuzzSeed] {
        let specific = Operation.allCases.count
        func ioctl(_ program: inout VirtioFuzz.Program, _ request: V4L2.Request, _ fields: [UInt32]) {
            program.specific(Operation.ioctl.rawValue)
            program.program.choice(
                V4L2.Request.allCases.firstIndex(of: request) ?? 0, of: V4L2.Request.allCases.count)
            program.program.byte(1)
            program.program.bytes(fields.flatMap { AML.bytes($0) })
            program.program.flag(false)
        }
        func queue(_ program: inout VirtioFuzz.Program, _ index: Int) {
            program.specific(Operation.buffer.rawValue)
            program.program.byte(1)
            program.program.choice(index, of: VirtioMedia.mostBuffers + 1)
            program.program.flag(false)
        }
        // Android's camera service: what the camera offers, a stream with a restore in it, and its end.
        var android = VirtioFuzz.Program(specific: specific)
        android.start(sizes: [64, 64], vectors: true)
        android.specific(Operation.events.rawValue)
        android.program.choice(7, of: 8)
        for _ in 0..<8 { android.program.flag(true) }
        android.specific(Operation.open.rawValue)
        android.program.flag(false)
        ioctl(&android, .queryControl, [0x8000_0000])
        ioctl(&android, .getControls, [0, 1])
        ioctl(&android, .enumerateFormats, [0, 1])
        ioctl(&android, .enumerateFrameSizes, [0, V4L2.motionJPEG])
        ioctl(&android, .enumerateFrameIntervals, [0, V4L2.motionJPEG, 1280, 720])
        ioctl(&android, .setFormat, [1, 0, 640, 480, V4L2.motionJPEG])
        ioctl(&android, .setParameters, [1, 0, 0, 1, 30])
        ioctl(&android, .requestBuffers, [4, 1, 1])
        for index in 0..<4 {
            ioctl(&android, .queryBuffer, [UInt32(index), 1])
            queue(&android, index)
        }
        ioctl(&android, .streamOn, [1])
        for index in 0..<4 {
            android.specific(Operation.pass.rawValue)
            android.program.byte(34)
            if index == 2 { android.specific(Operation.restore.rawValue) }
            queue(&android, index)
        }
        ioctl(&android, .streamOff, [1])
        ioctl(&android, .requestBuffers, [0, 1, 1])

        // Mapping, unmapping and closing in the middle of a stream.
        var closes = VirtioFuzz.Program(specific: specific)
        closes.start(sizes: [8, 8])
        closes.specific(Operation.open.rawValue)
        closes.program.flag(true)
        ioctl(&closes, .requestBuffers, [2, 1, 1])
        queue(&closes, 0)
        ioctl(&closes, .streamOn, [1])
        for command in [[4, 0, 1, 1, UInt32(VirtioMedia.bufferRoom)], [5, 0, 0, 0], [2, 0, 1, 0]] as [[UInt32]] {
            closes.specific(Operation.command.rawValue)
            closes.program.bytes(command.flatMap { AML.bytes($0) })
            closes.program.byte(23)
            closes.program.flag(false)
        }
        return [FuzzSeed("android", android.program.bytes), FuzzSeed("closes", closes.program.bytes)]
    }
}
