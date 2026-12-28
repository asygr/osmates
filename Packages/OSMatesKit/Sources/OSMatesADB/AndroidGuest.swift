import CryptoKit
import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// An Android machine's guest channel: adbd itself, with nothing of OSMates inside. Everything runs as adb's shell
// user, never as root.
public final class AndroidGuest: GuestAgent, GuestAgentUpdater {
    // adbd's own port, on vsock as on TCP.
    public static let port: UInt32 = 5555
    static let maximumProcesses = 64

    let connection: ADBConnection
    let shell: AndroidShell
    let dumps = Turnstile(1)
    let refs = Mutex(ElementRefs())
    private let deadline: GuestDeadline
    private let replyTimeout: Duration
    private let processes = Mutex<[String: AndroidProcess]>([:])
    private let tunnels = Mutex<[String: AndroidTunnel]>([:])

    private init(connection: ADBConnection, deadline: GuestDeadline, replyTimeout: Duration) {
        self.connection = connection
        self.deadline = deadline
        self.replyTimeout = replyTimeout
        shell = AndroidShell(connection: connection, deadline: deadline, replyTimeout: replyTimeout)
    }

    deinit {
        connection.close()
    }

    public static func connect(
        over handle: FileHandle, replyTimeout: Duration = .seconds(30),
        frozenTime: @escaping @Sendable () -> Duration = { .zero }, clock: any Clock<Duration> = SuspendingClock()
    ) async throws -> GuestAgentConnection {
        let deadline = GuestDeadline(clock: clock, frozenTime: frozenTime)
        let connection = try await ADBConnection.connect(over: handle, within: replyTimeout, on: deadline)
        let guest = AndroidGuest(connection: connection, deadline: deadline, replyTimeout: replyTimeout)
        let identity = try await guest.identity()
        let shell = guest.shell
        // A failure leaves no note in the guest, so the next connection tries again.
        Task { try? await shell.succeed(Self.bluetoothOff, within: .seconds(900)) }
        return GuestAgentConnection(identity: identity, agent: guest, updater: guest)
    }

    // The machine has no Bluetooth controller, and Android's app for it crashes every 25 s while Bluetooth is on. Done
    // once: Android keeps the note with its settings, so a person can turn Bluetooth on again.
    private static let bluetoothOff = """
        until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 2; done
        [ "$(settings get global osmates_bluetooth_off)" = null ] || exit 0
        cmd bluetooth_manager disable && settings put global osmates_bluetooth_off 1
        """

    // The image stands for the build: adbd comes with it.
    private func identity() async throws -> GuestAgentIdentity {
        let lines = try await lines(
            of: "getprop ro.build.version.release; getprop ro.build.fingerprint; uname -m", count: 3)
        let build = SHA256.hash(data: Data(lines[1].utf8)).map { String(format: "%02x", $0) }.joined()
        do {
            let identity = GuestAgentIdentity(
                version: "Android \(lines[0])", build: try GuestAgentBuild(build), system: .android,
                architecture: lines[2])
            try identity.validate()
            return identity
        } catch {
            throw connection.violation("a version or an architecture that isn't one")
        }
    }

    // The first lines a script writes, one for each command.
    private func lines(of script: String, count: Int) async throws -> [String] {
        let output = try await shell.succeed(script)
        let lines = String(decoding: output, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= count else { throw connection.violation("an answer of \(lines.count) lines") }
        return lines.map(String.init)
    }

    private static func unavailable(_ what: String) -> ServiceError {
        .guestFeatureUnavailable(FailureReason("\(what) in an Android guest"))
    }

    public var isConnected: Bool { connection.isConnected }
    public var lastHeard: SuspendingClock.Instant? { connection.lastHeard }

    // MARK: - Updates

    public func send(_ package: GuestAgentPackage) async throws {
        throw Self.unavailable("there is no agent to update")
    }

    public func apply(_ package: GuestAgentPackage) async throws {
        throw Self.unavailable("there is no agent to update")
    }

    public func close() {
        connection.close()
    }

    // MARK: - Programs

    public func startProcess(_ request: GuestProcessRequest, id: String, again: Bool) async throws
        -> GuestProcessStart
    {
        let process = try processes.withLock { processes -> AndroidProcess in
            if let known = processes[id] { return known }
            guard !again else { throw Self.noProcess(id) }
            if processes.count >= Self.maximumProcesses {
                let kept = SuspendingClock.now - GuestProcessLimits.keptUnasked
                processes = processes.filter { $0.value.isRunning || $0.value.lastAsked > kept }
            }
            guard processes.count < Self.maximumProcesses else {
                throw ServiceError.guestAgentBusy("\(Self.maximumProcesses) programs are kept already.")
            }
            let process = try AndroidProcess(request, id: id, on: shell)
            processes[id] = process
            return process
        }
        do {
            return try await process.started()
        } catch let error as ServiceError {
            _ = processes.withLock { $0.removeValue(forKey: id) }
            throw error
        }
    }

    private static func noProcess(_ id: String) -> ServiceError {
        .noSuchGuestProcess("Android runs no program \(id): one ends with the connection that started it.")
    }

    private func process(_ id: String) throws -> AndroidProcess {
        guard let process = processes.withLock({ $0[id] }) else { throw Self.noProcess(id) }
        return process
    }

    public func writeInput(
        _ data: Data, at offset: UInt64, closing: Bool, to process: String, waiting wait: Duration
    ) async throws -> UInt64 {
        try await self.process(process).write(data, at: offset, closing: closing, waiting: wait)
    }

    public func readOutput(
        _ stream: GuestOutputStream, of process: String, at offset: UInt64, length: Int, waiting wait: Duration
    ) async throws -> GuestOutputChunk {
        try await self.process(process).read(stream, at: offset, length: length, waiting: wait)
    }

    public func waitForProcess(_ process: String, upTo wait: Duration) async throws -> GuestProcessState {
        try await self.process(process).wait(upTo: wait)
    }

    public func signalProcess(_ process: String, with signal: GuestSignal) async throws {
        try await self.process(process).signal(signal)
    }

    public func releaseProcess(_ process: String) async throws {
        guard let released = processes.withLock({ $0.removeValue(forKey: process) }) else {
            throw Self.noProcess(process)
        }
        await released.release()
    }

    // MARK: - Files

    public func read(_ path: String, offset: UInt64, length: Int) async throws -> GuestFileChunk {
        try GuestFile.validateRead(path: path, length: length)
        let data = try await shell.succeed(
            "dd \(Self.quoted("if=", path)) bs=65536 iflag=skip_bytes,count_bytes skip=\(offset) count=\(length) status=none",
            limit: length)
        return GuestFileChunk(data: data, isEnd: data.count < length)
    }

    public func write(_ chunk: GuestFileWrite) async throws {
        try chunk.validate()
        guard chunk.owner == nil || chunk.owner == "shell" else {
            throw Self.unavailable("files belong to the shell user")
        }
        let path = ADBShellReader.quoted(chunk.path)
        var script = ""
        if chunk.truncates {
            // The other chunks open the file again, so its owner keeps the right to write; shared storage has no modes.
            let mode = String((chunk.mode ?? 0o644) | 0o200, radix: 8)
            script = ": > \(path) || exit 1\nchmod \(mode) \(path) 2>/dev/null\n"
        }
        script +=
            "dd \(Self.quoted("of=", chunk.path)) bs=65536 conv=notrunc oflag=seek_bytes seek=\(chunk.offset) status=none"
        _ = try await shell.succeed(script, input: chunk.data)
    }

    private static func quoted(_ option: String, _ path: String) -> String {
        ADBShellReader.quoted(option + path)
    }

    public func status(ofFile path: String) async throws -> GuestFileStatus {
        try GuestFile.validate(path: path)
        guard path.utf8.count <= 1024 else { throw GuestRequestError.invalidPath(path) }
        let connection = connection
        return try await deadline.within(
            replyTimeout, orThrow: .guestRequestFailed("Android didn't answer within \(replyTimeout).")
        ) {
            do {
                let sync = ADBSync(
                    stream: try await connection.open("sync:"),
                    hasVersion2: connection.banner?.features.contains("stat_v2") == true)
                do {
                    return try await Self.status(sync.stat(path, followsLinks: true))
                } catch ADBSync.Failure.system(let number) {
                    // A link that leads nowhere is described itself.
                    if let link = try? await sync.stat(path, followsLinks: false), Self.status(link).kind == .symlink {
                        return Self.status(link)
                    }
                    throw ServiceError.guestRequestFailed(
                        "cannot read \(GuestText.escaped(path)): \(Self.systemError(number))")
                }
            } catch let error as ADBProtocolError {
                throw connection.violation(error.words)
            } catch is ADBStreamError {
                throw ServiceError.guestRequestFailed("Android's adbd ended the request for a file's status.")
            }
        }
    }

    private static func status(_ stat: ADBSync.Stat) -> GuestFileStatus {
        let kind: GuestFileKind =
            switch stat.mode & 0o170000 {
            case 0o100000: .file
            case 0o040000: .directory
            case 0o120000: .symlink
            default: .other
            }
        return GuestFileStatus(kind: kind, size: stat.size)
    }

    // Linux and macOS number the errors a path meets alike, but for these.
    private static func systemError(_ number: UInt32) -> String {
        switch number {
        case 36: String(cString: strerror(ENAMETOOLONG))
        case 40: String(cString: strerror(ELOOP))
        case 1...34 where number != 11: String(cString: strerror(Int32(number)))
        default: "error \(number)"
        }
    }

    public func digest(ofFile path: String) async throws -> GuestFileDigest {
        try GuestFile.validate(path: path)
        let quoted = ADBShellReader.quoted(path)
        let missing = ADBShellReader.quoted("\(path) is not a regular file")
        let output = try await shell.succeed(
            "[ -f \(quoted) ] || { echo \(missing) >&2; exit 1; }\nstat -L -c %s \(quoted) && sha256sum < \(quoted)",
            within: GuestRequest.digestDeadline)
        let words = String(decoding: output, as: UTF8.self).split { $0 == "\n" || $0 == " " }
        guard words.count >= 2, let size = UInt64(words[0]),
            String(words[1]).isASCIIHex(count: 64, allowingUppercase: false)
        else { throw connection.violation("a digest that isn't SHA-256") }
        return GuestFileDigest(size: size, sha256: String(words[1]))
    }

    public func flushDisks() async throws {
        _ = try await shell.succeed("sync")
    }

    // MARK: - The guest

    // The alarm service sets it for a caller with SET_TIME, which the shell has; date asks the kernel, which refuses.
    public func setClock(to date: Date) async throws {
        let milliseconds = date.timeIntervalSince1970 * 1000
        guard (0..<4e12).contains(milliseconds) else {
            throw ServiceError.invalidGuestRequest("Android's clock can't show \(date).")
        }
        _ = try await shell.succeed("cmd alarm set-time \(Int64(milliseconds))")
    }

    // Through Android's own shutdown: `reboot -p` goes to init and loses settings written just before.
    public func powerOff() async throws {
        do {
            _ = try await shell.succeed("svc power shutdown")
        } catch  where !connection.isConnected {
            // It went down before the command said so.
        }
    }

    public func info() async throws -> GuestInfo {
        let lines = try await lines(
            of: "uname -n; getprop ro.build.version.release; uname -r; date +%s.%N; ip -o addr show", count: 4)
        let field = { (text: String) in
            GuestText.cut(GuestText.printable(text), maximumBytes: GuestInfo.maximumField).text
        }
        // "2: eth0    inet 10.0.2.15/24 brd 10.0.2.255 scope global eth0"
        let addresses = lines.dropFirst(4).lazy.compactMap { line -> GuestAddress? in
            let words = line.split(separator: " ")
            guard words.count >= 4, words[2] == "inet" || words[2] == "inet6",
                let address = words[3].split(separator: "/").first.map(String.init), IPAddress(address) != nil,
                words[1].utf8.count <= GuestInfo.maximumInterface
            else { return nil }
            return GuestAddress(interface: GuestText.printable(String(words[1])), address: address)
        }
        return GuestInfo(
            hostname: field(lines[0]), operatingSystem: "Android \(field(lines[1]))", kernel: field(lines[2]),
            addresses: Array(addresses.prefix(GuestInfo.maximumAddresses)),
            time: Double(lines[3]).flatMap { (0..<4e9).contains($0) ? Date(timeIntervalSince1970: $0) : nil })
    }

    public func listeningPorts() async throws -> ListeningPorts {
        let output = try await shell.succeed("cat /proc/net/tcp /proc/net/tcp6", limit: 4 << 20)
        let listeners = String(decoding: output, as: UTF8.self).split(separator: "\n").lazy.compactMap(Self.listener)
        let some = Array(listeners.prefix(ListeningPorts.maximumListeners + 1))
        return ListeningPorts(
            listeners: Array(some.prefix(ListeningPorts.maximumListeners)),
            truncated: some.count > ListeningPorts.maximumListeners)
    }

    // "0: 0100007F:1F90 00000000:0000 0A ... uid": addresses in the CPU's order by words of 32 bits, 0A for LISTEN.
    static func listener(_ line: Substring) -> GuestListener? {
        let words = line.split(separator: " ")
        guard words.count >= 8, words[3] == "0A", let uid = UInt32(words[7]) else { return nil }
        let local = words[1].split(separator: ":")
        guard local.count == 2, let port = UInt16(local[1], radix: 16), port > 0,
            [8, 32].contains(local[0].utf8.count), local[0].utf8.count == local[0].count
        else { return nil }
        var bytes: [UInt8] = []
        var rest = local[0]
        while !rest.isEmpty {
            guard let word = UInt32(rest.prefix(8), radix: 16) else { return nil }
            withUnsafeBytes(of: word.littleEndian) { bytes.append(contentsOf: $0) }
            rest = rest.dropFirst(8)
        }
        let isMapped = bytes.count == 16 && bytes.prefix(10).allSatisfy { $0 == 0 } && bytes[10...11] == [0xFF, 0xFF]
        let address =
            bytes.count == 4 || isMapped
            ? IPAddress(bytes.suffix(4).map(String.init).joined(separator: "."))
            : IPv6Address(bytes: bytes).map(IPAddress.ipv6)
        // Apps' uids start at 10000.
        return address.map { GuestListener(address: $0, port: port, system: uid % 100_000 < 10_000) }
    }

    public func sessionState() async throws -> GuestSessionState {
        try await sessionState(within: replyTimeout)
    }

    public func sessionState(within timeout: Duration) async throws -> GuestSessionState {
        let booted = try await shell.succeed("getprop sys.boot_completed", within: timeout) == Data("1\n".utf8)
        return GuestSessionState(isGraphical: true, user: booted ? "Owner" : nil)
    }

    // MARK: - Tunnels

    public func openTunnel(_ request: GuestTunnelRequest) async throws -> IPAddress {
        guard GuestTunnelRequest.isID(request.id) else {
            throw ServiceError.invalidGuestRequest("\(request.id.debugDescription) is not a tunnel's id.")
        }
        let localhost = IPAddress.ipv4(IPv4Address(0x7F00_0001))
        if tunnels.withLock({ $0[request.id] != nil }) { return localhost }
        guard !request.again else { throw Self.noTunnel(request.id) }
        guard request.transport == .tcp else { throw Self.unavailable("adb carries no UDP") }
        guard request.target == .localhost || request.target == .address(localhost) else {
            throw ServiceError.guestConnectFailed(
                .notThisGuest, "Android's adbd connects to the guest's localhost alone")
        }
        let connection = connection
        do {
            let stream = try await deadline.within(
                request.timeout, orThrow: .guestConnectFailed(.timedOut, "nothing answered in \(request.timeout)")
            ) {
                try await connection.open("tcp:\(request.port)")
            }
            tunnels.withLock { $0[request.id] = AndroidTunnel(stream, clock: deadline.clock) }
            return localhost
        } catch ADBStreamError.refused {
            throw ServiceError.guestConnectFailed(.refused, "nothing in the guest listens on port \(request.port)")
        }
    }

    private static func noTunnel(_ id: String) -> ServiceError {
        .noSuchGuestTunnel("Android holds no tunnel \(id).")
    }

    private func tunnel(_ id: String) throws -> AndroidTunnel {
        guard let tunnel = tunnels.withLock({ $0[id] }) else { throw Self.noTunnel(id) }
        return tunnel
    }

    public func sendTunnel(_ data: Data, at offset: UInt64, closing: Bool, to tunnel: String) async throws
        -> GuestTunnelTaken
    {
        try self.tunnel(tunnel).send(data, at: offset, closing: closing)
    }

    public func readTunnel(
        _ tunnel: String, _ transport: ForwardTransport, at offset: UInt64, length: Int, waiting wait: Duration,
        room: Bool
    ) async throws -> GuestTunnelChunk {
        try await self.tunnel(tunnel).read(at: offset, length: length, waiting: wait, room: room)
    }

    public func closeTunnel(_ tunnel: String, reset: Bool) async throws {
        tunnels.withLock { $0.removeValue(forKey: tunnel) }?.close()
    }
}

// MARK: - What Android has no way for

extension AndroidGuest {
    public func homeFiles(_ request: HomeFileRequest) async throws -> HomeFileReply {
        throw Self.unavailable("there is no home folder")
    }

    public func checkNetwork(_ targets: [String], lookup: Bool, timeout: Duration) async throws -> NetworkCheck {
        throw Self.unavailable("no tool asks the name servers")
    }

    public func loginFocus(waiting wait: Duration) async throws -> LoginFocus {
        throw Self.unavailable("there is no login window")
    }

    public func watchClipboard(after sequence: UInt64?, waiting wait: Duration) async throws -> GuestClipboardState {
        throw Self.unavailable("the clipboard isn't shared")
    }

    public func readClipboard(_ part: ClipboardPart, of state: GuestClipboardState) async throws -> ClipboardContent {
        throw Self.unavailable("the clipboard isn't shared")
    }

    public func setClipboard(_ content: ClipboardContent, origin: ClipboardOrigin, concealed: Bool) async throws
        -> UInt64
    {
        throw Self.unavailable("the clipboard isn't shared")
    }

    public func setDisplay(_ display: DisplaySpec, on index: Int, mayShowAnotherSize: Bool) async throws
        -> GuestDisplayState
    {
        throw Self.unavailable("the display keeps its size")
    }

    public func displayLayout() async throws -> DesktopLayout {
        throw Self.unavailable("there is no desktop to arrange displays on")
    }

    public func watchDisplayLayout(after generation: UInt64?, waiting wait: Duration) async throws -> DesktopLayout {
        throw Self.unavailable("there is no desktop to arrange displays on")
    }

    public func arrangeDisplays(_ places: [DesktopPlace], primary: Int?, units: DesktopLayout.Units) async throws
        -> DesktopLayout
    {
        throw Self.unavailable("there is no desktop to arrange displays on")
    }

    public func dropFiles(_ paths: [String], at point: DisplayPoint) async throws -> DropEffect {
        throw Self.unavailable("files can't be dropped on the screen")
    }

    public func takeDraggedFiles(at point: DisplayPoint) async throws -> [GuestDraggedFile] {
        throw Self.unavailable("files can't be dragged off the screen")
    }

    public func dragWindowReady() async throws {
        throw Self.unavailable("files can't be dragged")
    }

    public func mountShares(generation: String, names: [String], force: Bool) async throws -> ShareMount {
        throw Self.unavailable("shared folders can't be mounted")
    }

    public func replayShareChanges(_ items: [ShareReplay]) async throws -> ShareReplayResult {
        throw Self.unavailable("shared folders can't be mounted")
    }

    public func growDisk(to size: UInt64) async throws -> GuestDiskGrowth {
        throw Self.unavailable("the disk's partitions aren't grown from outside")
    }

    public func usbControllers() async throws -> [GuestUSBController] {
        throw Self.unavailable("the USB controllers can't be read")
    }

    public func keyboardLayout() async throws -> GuestKeyboardLayout {
        throw Self.unavailable("the keyboard layout can't be read")
    }

    public func registerRosetta(again: Bool) async throws -> Bool {
        throw Self.unavailable("Rosetta can't be registered")
    }

    public func nextHostCall(waiting wait: Duration) async throws -> GuestHostCall? {
        throw Self.unavailable("no program asks OSMates")
    }

    public func answerHostCall(_ id: GuestHostCallID, _ answer: GuestHostAnswer) async throws -> Bool {
        throw Self.unavailable("no program asks OSMates")
    }

    public func sendNotice(_ notice: GuestNotice) async throws {
        throw Self.unavailable("no program asks OSMates")
    }

    public func locale() async throws -> GuestLocaleState {
        throw Self.unavailable("the locale isn't set from the Mac")
    }

    public func setLocale(_ locale: MacOSLocale) async throws -> GuestLocaleSetting {
        throw Self.unavailable("the locale isn't set from the Mac")
    }

    public func setTrust(_ request: GuestTrustRequest) async throws -> GuestTrustState {
        throw Self.unavailable("the shell user can't change what the system trusts")
    }

    public func bitLocker(_ request: BitLockerRequest) async throws -> BitLockerAnswer {
        throw Self.unavailable("there is no BitLocker")
    }

    public func deviceDrivers(matching id: String) async throws -> [GuestDeviceDriver] {
        throw Self.unavailable("there are no Windows drivers")
    }

    public func installDriver(_ inf: String, on id: String) async throws -> Bool {
        throw Self.unavailable("there are no Windows drivers")
    }

    public func stopDevices(matching id: String) async throws -> [String] {
        throw Self.unavailable("there are no Windows drivers")
    }

    public func startDevices(matching id: String) async throws -> [String] {
        throw Self.unavailable("there are no Windows drivers")
    }
}
