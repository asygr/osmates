import CryptoKit
import Darwin
import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization
import Testing

@testable import OSMatesADB

// Scripts run in this Mac's sh, so what they quote is read by a real shell.
@Suite(.timeLimit(.minutes(1))) struct AndroidGuestTests {
    static func connect(
        delaysAcks: Bool = true, features: String = "shell_v2,cmd,stat_v2",
        services: @escaping @Sendable (String) -> FakeADBD.Service? = { _ in nil }
    ) async throws -> (any GuestAgent, GuestAgentConnection) {
        let (handle, _) = FakeADBD.start(delaysAcks: delaysAcks, features: features) {
            services($0) ?? MacShell.service($0)
        }
        let connection = try await AndroidGuest.connect(over: handle)
        return (try #require(connection.agent), connection)
    }

    // Answers a script that holds `words`, and gives the scripts it answered.
    static func answering(
        _ words: String, _ output: String = "", error: String = "", status: UInt8 = 0
    ) -> @Sendable (String) -> FakeADBD.Service? {
        { name in
            guard name.contains(words) else { return nil }
            return { stream in stream.answer(output, error: error, status: status) }
        }
    }

    static func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "osmates-adb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func run(_ guest: any GuestAgent, _ request: GuestProcessRequest, input: Data = Data()) async throws
        -> (output: Data, error: Data, state: GuestProcessState)
    {
        let id = GuestProcessID.makeProcess()
        _ = try await guest.startProcess(request, id: id, again: false)
        async let output = all(of: .standardOutput, id, guest)
        async let error = all(of: .standardError, id, guest)
        var sent = 0
        while request.takesInput {
            let piece = Data(input.dropFirst(sent).prefix(GuestProcessLimits.maximumChunk))
            sent = Int(
                try await guest.writeInput(
                    piece, at: UInt64(sent), closing: sent + piece.count == input.count, to: id, waiting: .seconds(5)))
            if sent == input.count { break }
        }
        let result = (try await output, try await error)
        let state = try await guest.waitForProcess(id, upTo: .seconds(10))
        try await guest.releaseProcess(id)
        return (result.0, result.1, state)
    }

    static func all(of stream: GuestOutputStream, _ id: String, _ guest: any GuestAgent) async throws -> Data {
        var data = Data()
        while true {
            let chunk = try await guest.readOutput(
                stream, of: id, at: UInt64(data.count), length: GuestProcessLimits.maximumChunk, waiting: .seconds(5))
            data += chunk.data
            if chunk.isEnd { return data }
        }
    }

    @Test func itSaysWhoItIs() async throws {
        let (guest, connection) = try await Self.connect()
        #expect(connection.identity.system == .android)
        #expect(connection.identity.version == "Android 17")
        #expect(guest.isConnected)
        let session = try await guest.sessionState()
        #expect(session.isGraphical && session.user != nil && session.isLocked == nil)
        await #expect(throws: ServiceError.self) { _ = try await guest.locale() }
        connection.updater.close()
        #expect(!guest.isConnected)
    }

    @Test func anAnswerWithoutALineIsRefused() {
        let whole = "17\ngeneric/fake/fake:17/test/1:userdebug/test-keys\narm64\n"
        #expect(throws: Never.self) { _ = try AndroidAnswers.identity(Data(whole.utf8)) }
        for lines in ["", "17\narm64\n", "17\narm64"] {
            let error = #expect(throws: ADBProtocolError.self) { _ = try AndroidAnswers.identity(Data(lines.utf8)) }
            #expect(error?.words.contains("lines") == true, "\(lines)")
        }
    }

    // The exit code alone would be the last command's.
    @Test func aCommandThatFailsAmongOthersIsSaid() async throws {
        let error = await #expect(throws: ServiceError.self) {
            _ = try await Self.connect { name in
                guard name.contains("uname -m") else { return nil }
                return MacShell.service(name.replacing("getprop ro.build.fingerprint", with: "ls /no/such"))
            }
        }
        #expect(error?.description.contains("/no/such") == true)
    }

    // MARK: - Programs

    @Test func wordsReachTheProgramAsTheyAre() async throws {
        let (guest, _) = try await Self.connect()
        let words = ["a b", "it's", "$HOME `id` \"q\"", "tệp ảnh 写真 🙂", "", "-n", "line\nbreak", "\\", "*"]
        let result = try await Self.run(
            guest,
            GuestProcessRequest(
                ["/usr/bin/printf", "[%s]"] + words, environment: ["LANG": "C"], workingDirectory: "/tmp"))
        #expect(String(decoding: result.output, as: UTF8.self) == words.map { "[\($0)]" }.joined())
        #expect(result.state == GuestProcessState(isRunning: false, exitCode: 0))
        let variables = try await Self.run(
            guest,
            GuestProcessRequest(
                ["/bin/sh", "-c", "echo \"$A\"; pwd"], environment: ["A": "b 'c' $d"],
                workingDirectory: "/usr"))
        #expect(String(decoding: variables.output, as: UTF8.self) == "b 'c' $d\n/usr\n")
    }

    @Test func outputErrorAndExitCodeStayApart() async throws {
        let (guest, _) = try await Self.connect()
        let result = try await Self.run(
            guest, GuestProcessRequest(["/bin/sh", "-c", "echo out; echo err >&2; exit 7"]))
        #expect(result.output == Data("out\n".utf8))
        #expect(result.error == Data("err\n".utf8))
        #expect(result.state == GuestProcessState(isRunning: false, exitCode: 7))
    }

    @Test(arguments: [true, false]) func aLargeInputComesBackWhole(_ delaysAcks: Bool) async throws {
        let (guest, _) = try await Self.connect(delaysAcks: delaysAcks)
        let input = Data((0..<5_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        let result = try await Self.run(guest, GuestProcessRequest(["/bin/cat"], takesInput: true), input: input)
        #expect(result.output == input)
        #expect(result.state.exitCode == 0)
    }

    @Test func aProgramThatIsntThereFailsToStart() async throws {
        let (guest, _) = try await Self.connect()
        for request in [
            GuestProcessRequest(["no-such-program"]), GuestProcessRequest(["ls"], workingDirectory: "/no/such/folder"),
        ] {
            let error = await #expect(throws: ServiceError.self) {
                _ = try await guest.startProcess(request, id: GuestProcessID.makeProcess(), again: false)
            }
            #expect(error?.description.contains("no") == true)
        }
        for request in [
            GuestProcessRequest(["id"], user: "root"), GuestProcessRequest(["id"], runsOnDesktop: true),
            GuestProcessRequest(["id"], architecture: .x64),
        ] {
            await #expect {
                _ = try await guest.startProcess(request, id: GuestProcessID.makeProcess(), again: false)
            } throws: { if case ServiceError.guestFeatureUnavailable = $0 { true } else { false } }
        }
    }

    @Test func aSignalEndsTheProgramAndWhatItStarted() async throws {
        let (guest, _) = try await Self.connect()
        let id = GuestProcessID.makeProcess()
        let started = try await guest.startProcess(
            GuestProcessRequest(["/bin/sh", "-c", "sleep 50 & sleep 50"]), id: id, again: false)
        #expect(try await guest.startProcess(GuestProcessRequest(["true"]), id: id, again: true) == started)
        #expect(try await guest.waitForProcess(id, upTo: .milliseconds(50)).isRunning)
        try await guest.signalProcess(id, with: .terminate)
        let state = try await guest.waitForProcess(id, upTo: .seconds(10))
        #expect(state == GuestProcessState(isRunning: false, signal: 15))
        try await guest.signalProcess(id, with: .kill)
        try await guest.releaseProcess(id)
        await #expect(throws: ServiceError.self) { _ = try await guest.waitForProcess(id, upTo: .zero) }
        await #expect(throws: ServiceError.self) {
            _ = try await guest.startProcess(GuestProcessRequest(["true"]), id: id, again: true)
        }
    }

    @Test func aProgramPastItsTimeoutIsKilled() async throws {
        let (guest, _) = try await Self.connect()
        let result = try await Self.run(guest, GuestProcessRequest(["/bin/sleep", "50"], timeout: .milliseconds(300)))
        #expect(result.state == GuestProcessState(isRunning: false, signal: 9, timedOut: true))
    }

    @Test func outputLetGoOfIsSaidToBeGone() async throws {
        let (guest, _) = try await Self.connect()
        let id = GuestProcessID.makeProcess()
        _ = try await guest.startProcess(GuestProcessRequest(["/bin/echo", "0123456789"]), id: id, again: false)
        _ = try await guest.waitForProcess(id, upTo: .seconds(10))
        let chunk = try await guest.readOutput(.standardOutput, of: id, at: 4, length: 3, waiting: .zero)
        #expect(chunk == GuestOutputChunk(data: Data("456".utf8), offset: 4, isEnd: false))
        await #expect(throws: ServiceError.guestOutputDiscarded(available: 4)) {
            _ = try await guest.readOutput(.standardOutput, of: id, at: 0, length: 3, waiting: .zero)
        }
        await #expect(throws: ServiceError.guestInputClosed) {
            _ = try await guest.writeInput(Data([1]), at: 0, closing: false, to: id, waiting: .zero)
        }
    }

    @Test func aProgramWithoutAProcessIDClosesTheConnection() async throws {
        let (guest, _) = try await Self.connect(services: Self.answering("exec 'liar'", "not a number\n"))
        await #expect(throws: ServiceError.self) {
            _ = try await guest.startProcess(
                GuestProcessRequest(["liar"]), id: GuestProcessID.makeProcess(), again: false)
        }
        #expect(!guest.isConnected)
    }

    // MARK: - Files

    @Test(arguments: [true, false]) func aFileLargerThanTheWindowGoesInAndComesBack(_ delaysAcks: Bool) async throws {
        let (guest, _) = try await Self.connect(delaysAcks: delaysAcks)
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "tệp 'ảnh' 写真 $x.bin").path
        let content = Data((0..<3_500_000).map { UInt8(truncatingIfNeeded: $0 &* 13 >> 3) })
        let chunk = GuestFile.maximumChunk
        try await guest.write(
            GuestFileWrite(path: path, offset: 0, data: content.prefix(chunk), truncates: true, mode: 0o600))
        // The rest at once and out of order, as a transfer sends it.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for start in stride(from: chunk, to: content.count, by: chunk).reversed() {
                group.addTask {
                    let data = Data(content[start..<min(start + chunk, content.count)])
                    try await guest.write(
                        GuestFileWrite(path: path, offset: UInt64(start), data: data, truncates: false))
                }
            }
            try await group.waitForAll()
        }
        #expect(try Data(contentsOf: URL(filePath: path)) == content)
        #expect(try await guest.status(ofFile: path) == GuestFileStatus(kind: .file, size: UInt64(content.count)))
        let digest = SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
        #expect(
            try await guest.digest(ofFile: path) == GuestFileDigest(size: UInt64(content.count), sha256: digest))
        var read = Data()
        while true {
            let part = try await guest.read(path, offset: UInt64(read.count), length: chunk)
            read += part.data
            if part.isEnd { break }
        }
        #expect(read == content)
    }

    @Test(arguments: ["shell_v2,stat_v2", "shell_v2"]) func filesSayWhatTheyAre(_ features: String) async throws {
        let (guest, _) = try await Self.connect(features: features)
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try await guest.status(ofFile: folder.path).kind == .directory)
        let link = folder.appending(path: "nowhere").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/no/such/file")
        #expect(try await guest.status(ofFile: link).kind == .symlink)
        let error = await #expect(throws: ServiceError.self) {
            _ = try await guest.status(ofFile: folder.path + "/missing")
        }
        #expect(error?.description.contains("No such file or directory") == true)
        await #expect(throws: ServiceError.self) { _ = try await guest.digest(ofFile: folder.path) }
        await #expect(throws: ServiceError.self) {
            _ = try await guest.read(folder.path + "/missing", offset: 0, length: 10)
        }
        await #expect(throws: ServiceError.self) {
            try await guest.write(
                GuestFileWrite(path: folder.path + "/no/file", offset: 0, data: Data([1]), truncates: true))
        }
        #expect(guest.isConnected)
    }

    // MARK: - The guest

    @Test func infoReadsTheAddresses() async throws {
        let (guest, _) = try await Self.connect(
            services: Self.answering(
                "ip -o addr",
                """
                localhost
                17
                6.12.0-android17
                1798000000.250000000
                1: lo    inet 127.0.0.1/8 scope host lo\\       valid_lft forever preferred_lft forever
                2: eth0    inet 10.0.2.15/24 brd 10.0.2.255 scope global eth0
                2: eth0    inet6 fe80::1/64 scope link
                3: bad    inet not-an-address/8
                junk

                """))
        let info = try await guest.info()
        #expect(info.operatingSystem == "Android 17")
        #expect(info.kernel == "6.12.0-android17")
        #expect(info.time == Date(timeIntervalSince1970: 1_798_000_000.25))
        #expect(info.addresses.map(\.address) == ["127.0.0.1", "10.0.2.15", "fe80::1"])
        #expect(info.addresses.map(\.interface) == ["lo", "eth0", "eth0"])
    }

    @Test func listeningPortsAreReadFromTheKernelsTables() async throws {
        let (guest, _) = try await Self.connect(
            services: Self.answering(
                "/proc/net/tcp",
                """
                  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
                   0: 0100007F:1F90 00000000:0000 0A 00000000:00000000 00:00000000 00000000 10123        0 1 1 0
                   1: 0F02000A:0050 0200000A:1234 01 00000000:00000000 00:00000000 00000000 10123        0 1 1 0
                  sl  local_address                         remote_address                        st tx_queue
                   0: 00000000000000000000000000000000:0016 00000000000000000000000000000000:0000 0A 0:0 00:0 0 0 0 1
                   1: 0000000000000000FFFF00000F02000A:1F91 00000000000000000000000000000000:0000 0A 0:0 00:0 0 10001 0 1
                   2: zz:1F92 0:0 0A 0:0 00:0 0 10001 0 1

                """))
        let ports = try await guest.listeningPorts().ports
        #expect(ports.map(\.port) == [8080, 8081, 22])
        #expect(ports.map(\.system) == [false, false, true])
        #expect(ports.first?.guest?.endpoint(8080) == "localhost:8080")
        #expect(ports[1].guest?.endpoint(8081) == "10.0.2.15:8081")
    }

    @Test func theNetworkIsCheckedWithTheShellsTools() async throws {
        let targets = ["8.8.8.8:53", "1.1.1.1:53", "192.0.2.1:53", "192.0.2.2:53", "192.0.2.3:53"]
        let (guest, _) = try await Self.connect(
            services: Self.answering(
                "connect 4 192.0.2.3 53 &",
                """
                1 nc: connect: Connection refused
                0 connected
                PING a.root-servers.net (198.41.0.4) 56(84) bytes of data.
                3 nc: connect: Network is unreachable
                2 nc: Timeout

                """))
        let check = try await guest.checkNetwork(targets, lookup: true, timeout: .seconds(3))
        #expect(check.probes.map(\.target) == targets)
        #expect(check.probes.map(\.outcome) == [.connected, .refused, .timedOut, .unreachable, .timedOut])
        #expect(check.lookups.map(\.outcome) == [.answered])
    }

    @Test func aNameThatIsntFoundIsNoAnswer() async throws {
        let (guest, _) = try await Self.connect(services: Self.answering("a.root-servers.net", "0 connected\n"))
        let check = try await guest.checkNetwork(["8.8.8.8:53"], lookup: true, timeout: .seconds(3))
        #expect(check.probes.map(\.outcome) == [.connected] && check.lookups.map(\.outcome) == [.timedOut])
    }

    @Test(arguments: ["8.8.8.8", "8.8.8.8:0", "8.8.8.8:53;reboot", "$(reboot):53", "::1:53"])
    func aTargetThatIsntAnAddressAndPortNeverReachesTheShell(_ target: String) async throws {
        let (guest, _) = try await Self.connect(services: Self.answering("nc -z", "0 connected\n"))
        await #expect(throws: ServiceError.self) {
            _ = try await guest.checkNetwork([target], lookup: false, timeout: .seconds(3))
        }
    }

    @Test func theClockIsSetThroughTheAlarmService() async throws {
        let (guest, _) = try await Self.connect(services: Self.answering("cmd alarm set-time 1798000000123"))
        try await guest.setClock(to: Date(timeIntervalSince1970: 1_798_000_000.123))
        let (refusing, _) = try await Self.connect(
            services: Self.answering("cmd alarm set-time", error: "SecurityException: SET_TIME", status: 255))
        let error = await #expect(throws: ServiceError.self) { try await refusing.setClock(to: .now) }
        #expect(error?.description.contains("SET_TIME") == true)
    }

    @Test(arguments: ScreenTurn.allCases) func saysWhichWayTheScreenIsTurned(_ turn: ScreenTurn) async throws {
        let words = "mCurrentRotation=ROTATION_\(turn.rawValue)\n"
        let (guest, _) = try await Self.connect(services: Self.answering("dumpsys window displays", words))
        #expect(try await guest.screenTurn() == turn)
    }

    @Test func aRotationThatIsntOneClosesTheConnection() async throws {
        for words in ["", "mCurrentRotation=ROTATION_45\n", "mCurrentRotation=ROTATION_90 \n"] {
            let (guest, _) = try await Self.connect(services: Self.answering("dumpsys window displays", words))
            await #expect(throws: (any Error).self) { try await guest.screenTurn() }
            #expect(!guest.isConnected)
        }
    }

    @Test func theFirstStartSetsTheTimeZoneAndTurnsBluetoothOffOnce() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // The guest's commands, with `folder` as what it keeps; the second check finds it booted.
        let commands = """
            cd '\(folder.path)'
            sleep() { touch booted; }
            getprop() { [ ! -f booted ] || echo 1; }
            settings() { if [ $1 = put ]; then echo $4 > $3; else cat $3 2>/dev/null || echo null; fi; }
            cmd() { [ -f booted ] && echo "$@" >> asked && [ ! -f refuses ]; }

            """
        let ended = AsyncStream.makeStream(of: Void.self)
        let services: @Sendable (String) -> FakeADBD.Service? = { name in
            guard name.contains("bluetooth_manager"), let script = name.split(separator: ":", maxSplits: 1).last,
                let run = MacShell.service("shell,v2,raw:" + commands + String(script))
            else { return nil }
            return { stream in
                run(stream)
                ended.continuation.yield()
            }
        }
        FileManager.default.createFile(atPath: folder.appending(path: "refuses").path, contents: nil)
        var runs = ended.stream.makeAsyncIterator()
        for asked in [1, 2, 2] {
            let (guest, connection) = try await Self.connect(services: services)
            _ = await runs.next()
            let lines = try String(contentsOf: folder.appending(path: "asked"), encoding: .utf8).split(separator: "\n")
            let once = ["alarm set-timezone \(TimeZone.current.identifier)", "bluetooth_manager disable"]
            #expect(lines.map(String.init) == Array(repeating: once, count: asked).flatMap(\.self))
            #expect(guest.isConnected)
            connection.updater.close()
            try? FileManager.default.removeItem(at: folder.appending(path: "refuses"))
        }
    }

    // MARK: - Tunnels

    static func open(_ guest: any GuestAgent, _ target: ForwardTarget = .localhost, _ port: UInt16 = 80) async throws
        -> String
    {
        let request = GuestTunnelRequest(
            id: GuestTunnelRequest.newID(), transport: .tcp, target: target, port: port, timeout: .seconds(5))
        _ = try await guest.openTunnel(request)
        return request.id
    }

    @Test func aTunnelCarriesTheReplyAfterTheMacsEnd() async throws {
        let (guest, _) = try await Self.connect { name in
            guard name == "tcp:80" else { return name.hasPrefix("tcp:") ? nil : MacShell.service(name) }
            return { stream in
                let request = stream.read(exactly: 700_000)
                stream.write(request + Data("done".utf8))
            }
        }
        let tunnel = try await Self.open(guest)
        let request = Data((0..<700_000).map { UInt8(truncatingIfNeeded: $0) })
        let half = 400_000
        #expect(try await guest.sendTunnel(request.prefix(half), at: 0, closing: false, to: tunnel).taken == 400_000)
        // Sent again from its start, as after an answer that was lost.
        let taken = try await guest.sendTunnel(request.prefix(500_000), at: 0, closing: false, to: tunnel)
        #expect(taken.taken == 500_000)
        _ = try await guest.sendTunnel(Data(request.dropFirst(500_000)), at: 500_000, closing: true, to: tunnel)
        var reply = Data()
        while true {
            let chunk = try await guest.readTunnel(
                tunnel, .tcp, at: UInt64(reply.count), length: GuestTunnelLimits.maximumChunk, waiting: .seconds(5),
                room: false)
            reply += chunk.data
            if let end = chunk.end {
                #expect(end == .eof)
                break
            }
        }
        #expect(reply == request + Data("done".utf8))
        await #expect(throws: ServiceError.guestInputClosed) {
            _ = try await guest.sendTunnel(Data([1]), at: 700_000, closing: false, to: tunnel)
        }
        try await guest.closeTunnel(tunnel, reset: false)
        try await guest.closeTunnel(tunnel, reset: false)
    }

    @Test func tunnelsReachTheGuestsLocalhostAlone() async throws {
        let (guest, _) = try await Self.connect { name in
            guard name.hasPrefix("tcp:") else { return nil }
            return { stream in stream.waitForEnd() }
        }
        await #expect {
            _ = try await Self.open(guest, .address(IPAddress("10.0.2.15") ?? .ipv6(.loopback)))
        } throws: { if case ServiceError.guestConnectFailed(.notThisGuest, _) = $0 { true } else { false } }
        let (closed, _) = try await Self.connect { $0.hasPrefix("tcp:") ? nil : MacShell.service($0) }
        await #expect {
            _ = try await Self.open(closed)
        } throws: { if case ServiceError.guestConnectFailed(.refused, _) = $0 { true } else { false } }
        let udp = GuestTunnelRequest(id: GuestTunnelRequest.newID(), transport: .udp, target: .localhost, port: 53)
        await #expect(throws: ServiceError.self) { _ = try await guest.openTunnel(udp) }
        await #expect(throws: ServiceError.self) {
            _ = try await guest.sendTunnel(Data(), at: 0, closing: false, to: GuestTunnelRequest.newID())
        }
    }

    @Test func aPowerOffWhileAndroidStartsIsTakenAndWaitsThere() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (booted, off) = (folder.appending(path: "booted"), folder.appending(path: "off"))
        let (guest, _) = try await Self.connect {
            MacShell.service(
                $0.replacing("getprop sys.boot_completed", with: "cat \(booted.path) 2>/dev/null")
                    .replacing("svc power shutdown", with: "touch \(off.path)"))
        }
        try await guest.powerOff()
        try await Task.sleep(for: .milliseconds(1500))
        #expect(!FileManager.default.fileExists(atPath: off.path))
        try Data("1\n".utf8).write(to: booted)
        while !FileManager.default.fileExists(atPath: off.path) { try await Task.sleep(for: .milliseconds(20)) }

        try FileManager.default.removeItem(at: off)
        try await guest.powerOff()
        #expect(FileManager.default.fileExists(atPath: off.path))
    }

    @Test func aTunnelThatIsQuietAfterTheMacsEndCloses() async throws {
        let ended = Mutex(false)
        let (handle, _) = FakeADBD.start { _ in
            { stream in
                stream.waitForEnd()
                ended.withLock { $0 = true }
            }
        }
        let connection = try await ADBConnectionTests.connect(handle)
        let tunnel = AndroidTunnel(
            try await connection.open("tcp:1"), clock: SuspendingClock(), idle: .milliseconds(100))
        _ = try tunnel.send(Data([1]), at: 0, closing: true)
        let chunk = try await tunnel.read(at: 0, length: 10, waiting: .seconds(10), room: false)
        #expect(chunk.end == .eof)
        while !ended.withLock(\.self) { try await Task.sleep(for: .milliseconds(5)) }
    }
}
