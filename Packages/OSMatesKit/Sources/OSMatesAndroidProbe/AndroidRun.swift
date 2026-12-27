import Darwin
import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

@testable import OSMatesHypervisor

// One run of the machine, with a log for each console that has something to say.
final class AndroidRun: Sendable {
    // Two on adbd's ports: the image's own over vsock.
    static let bridgePorts: [UInt32] = [5555, 6520]
    static let display = DisplaySpec(width: 720, height: 1280)

    private let folder: MachineFolder
    private let logs: URL
    private let machine: HypervisorMachine
    private let uart: LogFile
    private let started = ContinuousClock.now
    private let bridgePort = Mutex<UInt32?>(nil)

    init(folder: MachineFolder, logs: URL) throws {
        self.folder = folder
        self.logs = logs
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let boot = FirmwareBoot(code: folder.firmware, variables: folder.variables, processor: .standard)
        // As a Linux guest: PSCI, the device tree, the virtio socket, entropy and balloon devices.
        let spec = VirtualMachineSpec(
            id: VirtualMachineID(UUID(uuidString: "0A7D2C1E-6F0B-4B7A-9D43-5B1B5E1A0D17") ?? UUID()),
            name: "android", cpuCount: MachineFolder.cpuCount, memorySize: MachineFolder.memorySize,
            boot: .firmware(boot),
            disks: [
                DiskSpec(image: folder.system, readOnly: false), DiskSpec(image: folder.instance, readOnly: false),
            ],
            display: Self.display, serialConsoleLog: logs.appending(path: "uart.log"), guestSystem: .linux)
        try spec.validate()
        let started = started
        uart = try LogFile(logs.appending(path: "uart.log"), since: started)
        let kernel = try LogFile(logs.appending(path: "kernel.log"), since: started) { line, elapsed in
            if line.contains("VIRTUAL_DEVICE_") || line.contains("Kernel panic") || line.contains("reboot: ") {
                print(String(format: "%8.2f kernel: ", elapsed / .seconds(1)) + line)
            }
        }
        var board = AndroidBoard()
        board.outputs[.kernel] = { kernel.append($0) }
        for port in AndroidConsole.allCases where ![.kernel, .oemLock, .sensorsControl].contains(port) {
            let log = try LogFile(logs.appending(path: "hvc\(port.rawValue)-\(port).log"), since: started)
            board.outputs[port] = { log.append($0) }
        }
        machine = try HypervisorMachine(
            spec: spec, boot: boot, powerSource: HypervisorEngine.PowerSource(battery: { nil }, onChange: { _ in }),
            diskImages: FolderCopier(), serialPortID: DeviceIdentifiers.serialPort, consoleLogs: uart,
            engineRevision: "android-probe", macOS: HostMacOS(ProcessInfo.processInfo.operatingSystemVersion),
            android: board)
    }

    func run(restoring: Bool) async throws {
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
        case "tap":
            let numbers = rest.split(separator: " ").compactMap { Int($0) }
            guard numbers.count == 2 else { throw ProbeError.usage("tap <x> <y>") }
            try await machine.perform(
                [
                    .click(
                        at: DisplayPoint(x: numbers[0], y: numbers[1]), button: .left, count: 1, modifiers: [])
                ], shown: nil)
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

    private func printStatistics() {
        say("the UART's open line: \(uart.partialLine)")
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
