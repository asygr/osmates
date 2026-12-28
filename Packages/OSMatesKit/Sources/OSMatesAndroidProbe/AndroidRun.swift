import CoreImage
import Darwin
import Foundation
import IOSurface
import OSMatesApplication
import OSMatesDomain
import Synchronization

@testable import OSMatesHypervisor

// One run of the machine, with a log for each console that has something to say.
final class AndroidRun: Sendable {
    // Two on adbd's ports: the image's own over vsock.
    static let bridgePorts: [UInt32] = [5555, 6520]
    static let id = VirtualMachineID(UUID(uuidString: "0A7D2C1E-6F0B-4B7A-9D43-5B1B5E1A0D17") ?? UUID())

    private let folder: MachineFolder
    private let logs: URL
    private let machine: HypervisorMachine
    private let uart: LogFile
    private let network: ProbeNetwork?
    private let started = ContinuousClock.now
    private let bridgePort = Mutex<UInt32?>(nil)

    init(folder: MachineFolder, logs: URL, options: ProbeOptions) async throws {
        self.folder = folder
        self.logs = logs
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        var boot = FirmwareBoot(code: folder.firmware, variables: folder.variables, processor: .standard)
        var spec = VirtualMachineSpec(
            id: Self.id,
            name: "android", cpuCount: MachineFolder.cpuCount, memorySize: MachineFolder.memorySize,
            boot: .firmware(boot),
            disks: [
                DiskSpec(image: folder.system, readOnly: false), DiskSpec(image: folder.instance, readOnly: false),
                DiskSpec(image: folder.data, readOnly: false),
            ],
            network: options.network.map {
                .vmnet(
                    network: NetworkSpec(name: "android-probe", mode: $0), ownership: .worker,
                    macAddress: ProbeNetwork.macAddress)
            },
            display: options.display, serialConsoleLog: logs.appending(path: "uart.log"), guestSystem: .android,
            sound: SoundSettings(muted: true, microphone: options.hasMicrophone),
            camera: CameraSettings(on: options.hasCamera))
        if let bundle = folder.bundle {
            let (network, log) = (spec.network, spec.serialConsoleLog)
            spec = try await LibraryTrial.spec(of: bundle)
            guard case .firmware(let own) = spec.boot else { throw ProbeError.usage("the machine has no firmware") }
            (boot, spec.network, spec.serialConsoleLog) = (own, network, log)
        }
        try spec.validate()
        let ports = options.opensBridgePort ? [] : GuestOperatingSystem.android.closedPorts
        let network: ProbeNetwork? =
            if let mode = options.network {
                try await ProbeNetwork(mode: mode, machine: spec.id, closing: ports)
            } else { nil }
        self.network = network
        let started = started
        uart = try LogFile(logs.appending(path: "uart.log"), since: started)
        let kernel = try LogFile(logs.appending(path: "kernel.log"), since: started) { line, elapsed in
            if line.contains("VIRTUAL_DEVICE_") || line.contains("Kernel panic") || line.contains("reboot: ") {
                print(String(format: "%8.2f kernel: ", elapsed / .seconds(1)) + line)
            }
        }
        var board = AndroidBoard()
        board.outputs[.kernel] = { kernel.append($0) }
        for port in AndroidConsole.allCases where ![.kernel, .location, .oemLock, .sensorsControl].contains(port) {
            let log = try LogFile(logs.appending(path: "hvc\(port.rawValue)-\(port).log"), since: started)
            board.outputs[port] = { log.append($0) }
        }
        machine = try HypervisorMachine(
            spec: spec, boot: boot, powerSource: HypervisorEngine.PowerSource(battery: { nil }, onChange: { _ in }),
            diskImages: FolderCopier(),
            network: network.map { network in .init(link: network.link, rebind: { _ in network.link }) },
            serialPortID: DeviceIdentifiers.serialPort, sound: TestTone.host, consoleLogs: uart,
            engineRevision: "android-probe", camera: TestPicture.host,
            macOS: HostMacOS(ProcessInfo.processInfo.operatingSystemVersion),
            // Without a board of the probe's, the engine writes the settings disk as it does in the worker.
            android: folder.bundle == nil ? board : nil)
    }

    func run(restoring: Bool) async throws {
        // The worker's own, without which macOS holds a background process back (ADR-0053).
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "Runs a virtual machine")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let commands = logs.appending(path: "commands")
        unlink(commands.path)
        guard mkfifo(commands.path, 0o600) == 0 else { throw ProbeError.usage(String(cString: strerror(errno))) }
        let input = try FileHandle(forUpdating: commands)
        if restoring {
            let restored = try await machine.restore(from: SavedStateFiles(url: folder.saved), detached: false) {}
            say("restored memory of \(restored.savedAt)")
        } else {
            try await machine.start()
            say("started")
        }
        let reader = Task {
            for try await line in input.bytes.lines {
                do {
                    try await perform(line)
                } catch {
                    say("\(line): \(error)")
                }
                say("done: \(line)")
            }
        }
        for await event in machine.events {
            if case .restarted = event {
                say("event: restarted")
            } else {
                say("event: \(event)")
            }
        }
        reader.cancel()
        network?.stop()
        folder.printSizes()
        unlink(commands.path)
        exit(0)
    }

    private func say(_ text: String) {
        print(String(format: "%8.2f ", (ContinuousClock.now - started) / .seconds(1)) + text)
    }

    private func perform(_ line: String) async throws {
        let words = line.split(separator: " ", maxSplits: 1).map(String.init)
        let rest = words.count > 1 ? words[1] : ""
        switch words.first {
        case "shot":
            let shot = try await machine.screenshot(display: 0, maxPixelSize: nil)
            try shot.png.write(to: logs.appending(path: "\(rest).png"))
            say("\(rest).png is \(shot.width)x\(shot.height)")
        case "window":
            guard let png = await windowPicture() else { return say("the window has no picture") }
            try png.write(to: logs.appending(path: "\(rest).png"))
        case "bytes":
            let numbers = rest.split(separator: " ").compactMap { Int($0) }
            guard numbers.count == 2 else { throw ProbeError.usage("bytes <x> <y>") }
            printBytes(x: numbers[0], y: numbers[1])
        case "tap":
            let numbers = rest.split(separator: " ").compactMap { Int($0) }
            guard numbers.count == 2 else { throw ProbeError.usage("tap <x> <y>") }
            try await machine.perform(
                [
                    .click(
                        at: DisplayPoint(x: numbers[0], y: numbers[1]), button: .left, count: 1, modifiers: [])
                ], shown: nil)
        case "swipe":
            let numbers = rest.split(separator: " ").compactMap { Int($0) }
            guard numbers.count == 4 else { throw ProbeError.usage("swipe <x> <y> <x> <y>") }
            let path = (0...10).map { step in
                DisplayPoint(
                    x: numbers[0] + (numbers[2] - numbers[0]) * step / 10,
                    y: numbers[1] + (numbers[3] - numbers[1]) * step / 10)
            }
            try await machine.perform([.drag(path: path, button: .left, modifiers: [])], shown: nil)
        case "type": try await machine.perform([.type(rest)], shown: nil)
        case "key":
            guard let key = Key(name: rest, offersAndroid: true) else { throw ProbeError.usage("key <name>") }
            try await machine.perform([.press(Keystroke(key))], shown: nil)
        case "shell":
            let output = try await bridge { try $0.run("shell:\(rest)") }
            print(String(decoding: output, as: UTF8.self))
        case "install":
            let file = URL(filePath: rest)
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let output = try await bridge {
                try $0.run(
                    "exec:cmd package install -S \(size)", input: FileHandle(forReadingFrom: URL(filePath: rest)))
            }
            print(String(decoding: output, as: UTF8.self))
        case "port":
            guard let port = UInt32(rest) else { throw ProbeError.usage("port <number>") }
            let handle = try await machine.openTransport(port: port)
            try handle.close()
            say("port \(port) takes connections")
        case "forward":
            // What a port forward to the guest does: a connection in the guest to its own port.
            let answer = try await bridge { try $0.exchange("tcp:\(rest)", Bridge.greeting) }
            say("port \(rest) answered \(answer.count) bytes: \(String(decoding: answer.prefix(120), as: UTF8.self))")
        case "bridge":
            let machine = machine
            try BridgeSocket.listen(at: rest) { try await machine.openTransport(port: Self.bridgePorts[0]) }
            say("\(rest) leads to adbd")
        case "location":
            let numbers = rest.split(separator: " ").compactMap { Double($0) }
            let place = numbers.count == 2 ? MachineLocation.place(latitude: numbers[0], longitude: numbers[1]) : nil
            try place?.validate()
            guard rest == "off" || place != nil else { throw ProbeError.usage("location off | <latitude> <longitude>") }
            try await machine.setLocation(place)
        case "camera": try await machine.setCamera(CameraSettings(on: rest == "on"))
        case "microphone": try await machine.setSound(SoundSettings(muted: true, microphone: rest == "on"))
        case "agent": await machine.setAgentDrives(rest == "on")
        case "media":
            say("sound: \(String(describing: await machine.soundStatus()))")
            say("camera: \(String(describing: await machine.cameraStatus()))")
        case "hold": try await machine.pause()
        case "go": try await machine.resume()
        case "stats": printStatistics()
        case "suspend":
            try? FileManager.default.removeItem(at: folder.saved)
            try FileManager.default.createDirectory(at: folder.saved, withIntermediateDirectories: false)
            let began = ContinuousClock.now
            let saved = try await machine.suspend(into: SavedStateFiles(url: folder.saved)) { _ in }
            say("saved \(saved.bytes >> 20) MiB in \(ContinuousClock.now - began)")
        case "stop": try await machine.stop()
        default: throw ProbeError.usage("no such command")
        }
    }

    // A connection of its own for each service, off the cooperative pool.
    private func bridge(_ body: @escaping @Sendable (Bridge) throws -> Data) async throws -> Data {
        var last: any Error = ProbeError.bridge("adbd takes no connection")
        for port in bridgePort.withLock({ $0.map { [$0] } }) ?? Self.bridgePorts {
            do {
                let handle = try await machine.openTransport(port: port)
                let output = try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<Data, any Error>) in
                    Thread.detachNewThread {
                        continuation.resume(with: Result { try body(Bridge(handle)) })
                    }
                }
                bridgePort.withLock { $0 = port }
                return output
            } catch {
                last = ProbeError.bridge("vsock port \(port): \(error)")
            }
        }
        throw last
    }

    // The surface an app window draws, made from the picture the machine's window draws.
    @MainActor
    private func windowPicture() async -> Data? {
        let surfaces = FrameSurfaces(display: machine.displays[0])
        defer { surfaces.stop() }
        let surface = await withCheckedContinuation { (continuation: CheckedContinuation<IOSurface, Never>) in
            let first = Mutex<CheckedContinuation<IOSurface, Never>?>(continuation)
            surfaces.start { frame in
                first.withLock { $0.take() }?.resume(returning: frame.surface)
            }
        }
        let picture = CIImage(ioSurface: surface)
        return CGColorSpace(name: CGColorSpace.sRGB).flatMap {
            CIContext().pngRepresentation(of: picture, format: .RGBA8, colorSpace: $0)
        }
    }

    // The bytes of a pixel as the guest left them, beside the format it told the GPU.
    private func printBytes(x: Int, y: Int) {
        guard let gpu = machine.gpu as? VirtioGPU, case .gpu(let state) = gpu.capture(),
            let scanout = state.scanouts.first, let id = scanout.resource, let area = scanout.rectangle,
            let resource = state.resources.first(where: { $0.id == id })
        else { return say("no scanout") }
        let picture = scanout.framebuffer?.picture ?? resource
        let (left, top) = scanout.framebuffer == nil ? (area.x, area.y) : (0, 0)
        let start = ((top + y) * picture.width + left + x) * 4
        guard (0..<area.width).contains(x), (0..<area.height).contains(y) else { return say("outside the scanout") }
        let bytes = picture.pixels.dropFirst(start).prefix(4).map(String.init).joined(separator: " ")
        let kind = scanout.framebuffer == nil ? "resource" : "blob"
        say("scanout 0 shows \(kind) \(id), format \(picture.format); bytes at \(x), \(y): \(bytes)")
    }

    private func printStatistics() {
        say("the UART's open line: \(uart.partialLine)")
        var times = rusage()
        if getrusage(RUSAGE_SELF, &times) == 0 {
            let seconds = [times.ru_utime, times.ru_stime].reduce(0) {
                $0 + Double($1.tv_sec) + Double($1.tv_usec) / 1e6
            }
            say("CPU time \(String(format: "%.2f", seconds)) s")
        }
        var usage = rusage_info_current()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_CURRENT, $0)
            }
        }
        if result == 0 {
            say(
                "footprint \(usage.ri_phys_footprint >> 20) MiB, highest \(usage.ri_lifetime_max_phys_footprint >> 20) MiB"
            )
        }
        if let network { say(network.status) }
        folder.printSizes()
    }
}

// The probe takes no snapshots.
struct FolderCopier: DiskImageCopier {
    func clone(_ file: URL, to copy: URL) throws -> Duration {
        try FileManager.default.copyItem(at: file, to: copy)
        return .zero
    }

    func separate(_ file: URL) throws -> Duration? { nil }
}
