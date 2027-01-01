import CryptoKit
import Darwin
import Foundation
import OSMatesDomain
import OSMatesPlatform
import Synchronization
import Testing

@testable import OSMatesADB
@testable import OSMatesApplication

enum LiveGuest {
    static let socket = ProcessInfo.processInfo.environment["OSMATES_ANDROID_BRIDGE"]
}

// The adapter on a real guest: OSMatesAndroidProbe's `bridge` command makes the socket. It changes the screen and the
// clock, and turns Bluetooth off.
@Suite(
    .serialized, .timeLimit(.minutes(10)),
    .enabled(if: LiveGuest.socket != nil, "set OSMATES_ANDROID_BRIDGE to the probe's socket"))
struct AndroidGuestLiveTests {
    static let folder = "/data/local/tmp"

    static func open() throws -> FileHandle {
        let path = try #require(LiveGuest.socket)
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8.prefix($0.count - 1)) }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(connected == 0, "\(path): \(String(cString: strerror(errno)))")
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    static func connect(over handle: FileHandle? = nil) async throws -> any GuestAgent {
        let handle = try handle ?? open()
        let connection = try await AndroidGuest.connect(over: handle)
        print("connected to \(connection.identity)")
        return try #require(connection.agent)
    }

    // A script's output and error, with its end.
    static func sh(_ guest: any GuestAgent, _ script: String) async throws -> (String, String, GuestProcessState) {
        let result = try await AndroidGuestTests.run(guest, GuestProcessRequest(["sh", "-c", script]))
        return (
            String(decoding: result.output, as: UTF8.self), String(decoding: result.error, as: UTF8.self), result.state
        )
    }

    static func eventually(within limit: Duration, _ body: () async throws -> Bool) async throws -> Bool {
        let end = ContinuousClock.now + limit
        while ContinuousClock.now < end {
            if try await body() { return true }
            try await Task.sleep(for: .seconds(1))
        }
        return false
    }

    @Test func theGuestSaysWhatItIs() async throws {
        let guest = try await Self.connect()
        let info = try await guest.info()
        print(info)
        #expect(info.operatingSystem.hasPrefix("Android "))
        #expect(!info.addresses.isEmpty && info.time != nil)
        #expect(
            try await Self.eventually(within: .seconds(120)) { try await guest.sessionState().user == "Owner" })
        try await guest.flushDisks()
        await #expect(throws: ServiceError.self) {
            _ = try await guest.watchClipboard(after: nil, waiting: .zero)
        }
    }

    // As a drop on the window copies them: under their own names, or the next free one, and in the media index.
    @Test func droppedFilesReachDownloads() async throws {
        let guest = try await Self.connect()
        let folder = FileManager.default.temporaryDirectory.appending(path: "drop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appending(path: "album"), withIntermediateDirectories: true)
        let names = ["ảnh chụp.txt", ".hidden", "no-end", "-dash.txt", "album/one.txt"]
        for name in names { try Data(name.utf8).write(to: folder.appending(path: name)) }
        let paths = [names[0], names[1], names[2], names[3], "album"].map { folder.appending(path: $0).path }
        let clean = "cd /sdcard/Download && rm -rf ./-dash* 'ảnh chụp'* .hidden* no-end* album* .osmates-*"
        _ = try await Self.sh(guest, clean)
        for _ in 0..<2 {
            try await AndroidDrop.copy(
                paths, bytes: AndroidDrop.measure(paths, host: HostFiles()).bytes, host: HostFiles(),
                start: { request in
                    let id = GuestProcessID.makeProcess()
                    let started = try await guest.startProcess(request, id: id, again: false)
                    return AgentProcessChannel(agent: guest, process: started.process)
                }, progress: { _ in })
        }
        let (listed, _, _) = try await Self.sh(
            guest, "cd /sdcard/Download && ls -Ad ./-dash* .[!.]* 'ảnh chụp'* no-end* album* && cat 'album (1)/one.txt'"
        )
        print(listed)
        #expect(
            Set(listed.split(separator: "\n").map(String.init)) == [
                "./-dash.txt", "./-dash (1).txt", ".hidden", ".hidden (1)", "ảnh chụp.txt", "ảnh chụp (1).txt",
                "no-end", "no-end (1)", "album",
                "album (1)", "album/one.txt",
            ])
        let query = "content query --uri content://media/external/file --projection _display_name | grep 'ảnh chụp'"
        #expect(
            try await Self.eventually(within: .seconds(30)) {
                try await Self.sh(guest, query).0.split(separator: "\n").count == 2
            }, "Android's media index has them")
        _ = try await Self.sh(guest, clean)
    }

    @Test func theClockIsSetAndSetBack() async throws {
        let guest = try await Self.connect()
        if let time = try await guest.info().time { print("the clock is \(time.timeIntervalSinceNow) s off") }
        for offset in [-3600.0, 0] {
            try await guest.setClock(to: Date(timeIntervalSinceNow: offset))
            let time = try #require(try await guest.info().time)
            print("asked for \(offset) s from now, got \(time.timeIntervalSinceNow) s")
            #expect(abs(time.timeIntervalSinceNow - offset) < 5)
        }
    }

    @Test func programsKeepTheirStreamsAndTheirEnds() async throws {
        let guest = try await Self.connect()
        let (output, error, state) = try await Self.sh(guest, "id; echo lỗi >&2; exit 3")
        #expect(output.hasPrefix("uid=2000(shell)") && error == "lỗi\n" && state.exitCode == 3)
        let input = Data((0..<5_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let began = ContinuousClock.now
        let echoed = try await AndroidGuestTests.run(
            guest, GuestProcessRequest(["cat"], takesInput: true), input: input)
        print("5 MB there and back in \(ContinuousClock.now - began)")
        #expect(echoed.output == input && echoed.state.exitCode == 0)
        let id = GuestProcessID.makeProcess()
        _ = try await guest.startProcess(GuestProcessRequest(["sleep", "600"]), id: id, again: false)
        try await guest.signalProcess(id, with: .kill)
        #expect(try await guest.waitForProcess(id, upTo: .seconds(10)).signal == SIGKILL)
        try await guest.releaseProcess(id)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<16 {
                group.addTask {
                    let (output, _, _) = try await Self.sh(guest, "head -c 1000000 /dev/zero | wc -c; echo \(index)")
                    #expect(output == "1000000\n\(index)\n")
                }
            }
            try await group.waitForAll()
        }
    }

    // 128 MB through a program's input and output, as vm_push and vm_pull send their archives, with commands meanwhile.
    @Test func aLargeFileGoesInAndComesBackWhileCommandsAnswer() async throws {
        let guest = try await Self.connect()
        let path = "\(Self.folder)/osmates-large.bin"
        // The system's generator is slow for so many; this is xorshift from one of its numbers.
        var state = UInt64.random(in: 1 ... .max)
        let words = (0..<(16 << 20)).map { _ -> UInt64 in
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }
        let content = words.withUnsafeBytes { Data($0) }
        let done = Mutex(false)
        let answers = Task {
            var slowest = Duration.zero
            var count = 0
            while !done.withLock({ $0 }) {
                let began = ContinuousClock.now
                let answer = try await Self.sh(guest, "echo \(count)").0
                #expect(answer == "\(count)\n")
                slowest = max(slowest, ContinuousClock.now - began)
                count += 1
            }
            return (count, slowest)
        }
        var began = ContinuousClock.now
        let put = try await AndroidGuestTests.run(
            guest, GuestProcessRequest(["sh", "-c", "cat > \(path)"], takesInput: true), input: content)
        #expect(put.state.exitCode == 0)
        print("\(content.count) bytes in, in \(ContinuousClock.now - began)")
        let digest = SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
        #expect(
            try await guest.digest(ofFile: path) == GuestFileDigest(size: UInt64(content.count), sha256: digest))
        began = .now
        let got = try await AndroidGuestTests.run(guest, GuestProcessRequest(["cat", path]))
        print("\(got.output.count) bytes out, in \(ContinuousClock.now - began)")
        #expect(SHA256.hash(data: got.output).map { String(format: "%02x", $0) }.joined() == digest)
        print("sha256 \(digest)")
        done.withLock { $0 = true }
        let (count, slowest) = try await answers.value
        print("\(count) commands answered meanwhile, the slowest in \(slowest)")
        _ = try await Self.sh(guest, "rm \(path)")
    }

    @Test func aCancelledCommandEndsInTheGuest() async throws {
        let guest = try await Self.connect()
        let running = "ps -A -o ARGS | grep -c '^sleep 4242'"
        let adapter = try #require(guest as? AndroidGuest)
        let command = Task { try await adapter.shell.succeed("sleep 4242") }
        #expect(try await Self.eventually(within: .seconds(10)) { try await Self.sh(guest, running).0 == "1\n" })
        command.cancel()
        _ = await command.result
        #expect(try await Self.eventually(within: .seconds(10)) { try await Self.sh(guest, running).0 == "0\n" })
        // As the port ends one: its whole group goes, also a child.
        let id = GuestProcessID.makeProcess()
        _ = try await guest.startProcess(
            GuestProcessRequest(["sh", "-c", "sleep 4242 & sleep 4242"]), id: id, again: false)
        #expect(try await Self.eventually(within: .seconds(10)) { try await Self.sh(guest, running).0 == "2\n" })
        try await guest.signalProcess(id, with: .terminate)
        #expect(try await guest.waitForProcess(id, upTo: .seconds(10)).signal == SIGTERM)
        #expect(try await Self.sh(guest, running).0 == "0\n")
        try await guest.releaseProcess(id)
    }

    // The Mac's end goes away with programs running, as the worker's does. The shell user can't end adbd itself.
    @Test func aLostConnectionComesBack() async throws {
        let handle = try Self.open()
        let guest = try await Self.connect(over: handle)
        let running = "ps -A -o ARGS | grep -c '^sleep 4243'"
        let id = GuestProcessID.makeProcess()
        _ = try await guest.startProcess(GuestProcessRequest(["sleep", "4243"]), id: id, again: false)
        #expect(try await Self.eventually(within: .seconds(10)) { try await Self.sh(guest, running).0 == "1\n" })
        shutdown(handle.fileDescriptor, SHUT_RDWR)
        let error = await #expect(throws: ServiceError.self) {
            _ = try await guest.waitForProcess(id, upTo: .seconds(5))
        }
        print("a program of the lost connection: \(error.map(String.init(describing:)) ?? "")")
        #expect(!guest.isConnected)
        let again = try await Self.connect()
        #expect(try await Self.eventually(within: .seconds(10)) { try await Self.sh(again, running).0 == "0\n" })
    }

    @Test func filesKeepTheirBytes() async throws {
        let guest = try await Self.connect()
        let path = "\(Self.folder)/osmates tệp 'một'.bin"
        let content = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 17) })
        let chunk = GuestProcessLimits.maximumChunk
        for start in stride(from: 0, to: content.count, by: chunk) {
            let data = Data(content[start..<min(start + chunk, content.count)])
            try await guest.write(
                GuestFileWrite(path: path, offset: UInt64(start), data: data, truncates: start == 0, mode: 0o600))
        }
        let digest = try await guest.digest(ofFile: path)
        let expected = SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
        #expect(digest.size == UInt64(content.count) && digest.sha256 == expected)
        #expect(try await guest.status(ofFile: path) == GuestFileStatus(kind: .file, size: UInt64(content.count)))
        #expect(try await guest.status(ofFile: Self.folder).kind == .directory)
        let tail = try await guest.read(path, offset: 2_999_990, length: 100)
        #expect(tail.data == content.suffix(10) && tail.isEnd)
        _ = try await Self.sh(guest, "rm \(ADBShellReader.quoted(path))")
        let error = await #expect(throws: ServiceError.self) { _ = try await guest.status(ofFile: path) }
        #expect(error?.description.contains("No such file") == true)
        await #expect(throws: ServiceError.self) {
            _ = try await guest.read("/data/system/packages.xml", offset: 0, length: 100)
        }
    }

    @Test func anElementIsFoundAndTapped() async throws {
        let guest = try await Self.connect()
        _ = try await Self.sh(guest, "am start -W -a android.settings.SETTINGS")
        let size = try await Self.sh(guest, "wm size").0.split(separator: " ").last?.split(separator: "x")
        _ = try await Self.sh(guest, "wm dismiss-keyguard")
        let sides = try #require(size).compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let display = (width: sides[0], height: sides[1])
        let began = ContinuousClock.now
        let tree = try await guest.accessibilityTree(AccessibilityTreeRequest(), epoch: 1, display: display)
        print("\(tree.elements.count) elements in \(ContinuousClock.now - began)")
        for element in tree.elements.prefix(30) { print(element.depth, element.role, element.name, element.actions) }
        let target = try #require(tree.elements.last { $0.actions.contains(.invoke) && !$0.name.isEmpty })
        print("tapping \(target.name)")
        _ = try await guest.act(ElementAction(ref: target.ref, kind: .invoke), epoch: 1)
        let changed = try await Self.eventually(within: .seconds(20)) {
            let now = try await guest.accessibilityTree(AccessibilityTreeRequest(), epoch: 1, display: display)
            return now.elements.map(\.name) != tree.elements.map(\.name)
        }
        #expect(changed)
        _ = try await Self.sh(guest, "input keyevent KEYCODE_HOME")
    }

    // A server in the guest on every address: OSMates' tunnel and the Mac's own connection both reach it, and at adbd's
    // port, where it listens as well, the network drops what the Mac sends.
    @Test func theNetworkReachesTheGuestButNotAdbd() async throws {
        let guest = try await Self.connect()
        let server = GuestProcessID.makeProcess()
        _ = try await guest.startProcess(
            GuestProcessRequest(["toybox", "nc", "-L", "-p", "18080", "cat"]), id: server, again: false)
        let found = try await Self.eventually(within: .seconds(10)) {
            try await guest.listeningPorts().ports.contains { $0.port == 18080 }
        }
        #expect(found)
        let ports = try await guest.listeningPorts().ports
        print(ports)
        #expect(ports.contains { $0.port == 5555 }, "adbd has to listen for the check to say anything")
        let tunnel = try await AndroidGuestTests.open(guest, .localhost, 18080)
        _ = try await guest.sendTunnel(Data("xin chào".utf8), at: 0, closing: false, to: tunnel)
        let reply = try await guest.readTunnel(
            tunnel, .tcp, at: 0, length: 100, waiting: .seconds(10), room: false)
        #expect(reply.data == Data("xin chào".utf8))
        try await guest.closeTunnel(tunnel, reset: false)
        await #expect(throws: ServiceError.self) { _ = try await AndroidGuestTests.open(guest, .localhost, 18081) }

        let addresses = try await guest.info().addresses.filter { !$0.interface.hasPrefix("lo") }.map(\.address)
        try #require(!addresses.isEmpty)
        for address in addresses where !address.hasPrefix("fe80") {
            let open = try Self.reaches(address, 18080)
            let bridge = try Self.reaches(address, 5555)
            print("\(address): 18080 \(open), 5555 \(bridge)")
            #expect(open && !bridge)
        }
        try await guest.signalProcess(server, with: .kill)
        try await guest.releaseProcess(server)
    }

    static func reaches(_ address: String, _ port: Int) throws -> Bool {
        let nc = Process()
        nc.executableURL = URL(filePath: "/usr/bin/nc")
        nc.arguments = ["-z", "-G", "5", address, "\(port)"]
        try nc.run()
        nc.waitUntilExit()
        return nc.terminationStatus == 0
    }

    @Test func bluetoothIsOffAndItsAppStaysUp() async throws {
        let guest = try await Self.connect()
        let noted = try await Self.eventually(within: .seconds(180)) {
            try await Self.sh(guest, "settings get global osmates_first_start").0 == "1\n"
        }
        #expect(noted)
        #expect(try await Self.sh(guest, "settings get global bluetooth_on").0 == "0\n")
        let crashes = "dumpsys bluetooth_manager | grep -c CRASH"
        try await Task.sleep(for: .seconds(30))
        let before = try await Self.sh(guest, crashes).0
        try await Task.sleep(for: .seconds(60))
        #expect(try await Self.sh(guest, crashes).0 == before)
        // What a person turns on stays on, for the next connection too.
        _ = try await Self.sh(guest, "cmd bluetooth_manager enable")
        let again = try await Self.connect()
        try await Task.sleep(for: .seconds(10))
        #expect(try await Self.sh(again, "settings get global bluetooth_on").0 == "1\n")
        _ = try await Self.sh(guest, "cmd bluetooth_manager disable")
    }

    // Sends the package manager's commands as the install job does.
    static func install(_ files: [Data], in guest: any GuestAgent) async throws -> (said: String, code: Int32?) {
        let (created, _, _) = try await sh(guest, "cmd package install-create -S \(files.reduce(0) { $0 + $1.count })")
        let session = String(try #require(created.firstMatch(of: /install session \[([0-9]+)\]/)).1)
        for (index, file) in files.enumerated() {
            let words = ["cmd", "package", "install-write", "-S", "\(file.count)", session, "\(index).apk", "-"]
            let written = try await AndroidGuestTests.run(
                guest, GuestProcessRequest(words, takesInput: true), input: file)
            #expect(written.state.exitCode == 0)
        }
        let (output, error, state) = try await sh(guest, "cmd package install-commit \(session)")
        if state.exitCode != 0 { _ = try await sh(guest, "cmd package install-abandon \(session)") }
        return (output + error, state.exitCode)
    }

    // The image's own browser, installed over itself, since it is signed for this image.
    @Test func anAppInstallsAndStartsAndAFailureSaysWhy() async throws {
        let guest = try await Self.connect()
        let app = "org.chromium.webview_shell"
        let path = try await Self.sh(guest, "pm path \(app)").0
        let file = try #require(path.split(separator: "\n").first?.dropFirst("package:".count)).description
        let package = try await AndroidGuestTests.run(guest, GuestProcessRequest(["cat", file])).output
        let result = try await Self.install([package], in: guest)
        let installed = try await Self.sh(guest, "pm path \(app)").0
        print("\(package.count) bytes of \(file): \(result) now \(installed)")
        #expect(result.code == 0 && installed.contains("/data/app/"))
        let start = "am start -W $(cmd package resolve-activity --brief \(app) | tail -1)"
        print(try await Self.sh(guest, start))
        #expect(try await Self.eventually(within: .seconds(20)) { try await !Self.sh(guest, "pidof \(app)").0.isEmpty })
        _ = try await Self.sh(guest, "input keyevent KEYCODE_HOME; pm uninstall \(app)")

        for broken in [Data("no app".utf8), Data(package.prefix(package.count / 2))] {
            let refused = try await Self.install([broken], in: guest)
            print("\(broken.count) bytes: \(refused)")
            #expect(refused.code != 0 && refused.said.contains("INSTALL_"))
        }
        #expect(!(try await Self.sh(guest, "dumpsys package sessions").0.contains("mSealed=false")))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["OSMATES_ANDROID_POWER_OFF"] != nil))
    func aSettingWrittenJustBeforeThePowerOffIsThere() async throws {
        let guest = try await Self.connect()
        let value = ProcessInfo.processInfo.environment["OSMATES_ANDROID_POWER_OFF"] ?? ""
        _ = try await Self.sh(guest, "settings put global osmates_probe \(value)")
        let began = ContinuousClock.now
        try await guest.powerOff()
        #expect(try await Self.eventually(within: .seconds(90)) { !guest.isConnected })
        print("adbd was gone \(ContinuousClock.now - began) after the request")
    }
}
