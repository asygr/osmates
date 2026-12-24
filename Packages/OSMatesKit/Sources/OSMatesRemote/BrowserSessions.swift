import Crypto
import Foundation
import NIOCore
import OSMatesApplication
import OSMatesDomain

// One sign-in of a browser: its tickets, its sockets and its event streams are its own, and end with it.
final class BrowserSession: Sendable, Hashable {
    private struct State {
        var isOver = false
        var used: Date
        // Each open socket's end, by its connection.
        var open: [ObjectIdentifier: @Sendable () -> Void] = [:]
    }

    let id = UUID()
    let passkey: RemoteDeviceID
    let address: String
    let startedAt: Date
    let sockets: RemoteSockets
    let events: RemoteEvents
    private let state: Shared<State>

    init(passkey: RemoteDeviceID, address: String, at now: Date, sockets: RemoteSockets, events: RemoteEvents) {
        (self.passkey, self.address, self.startedAt) = (passkey, address, now)
        (self.sockets, self.events) = (sockets, events)
        state = Shared(State(used: now))
        sockets.update(paired: [passkey])
    }

    static func == (one: BrowserSession, other: BrowserSession) -> Bool { one === other }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    var expiresAt: Date { startedAt + TailnetListener.sessionLifetime / .seconds(1) }

    func isLive(at now: Date) -> Bool {
        state.withLock { state in
            !state.isOver && now < expiresAt
                && (!state.open.isEmpty || now < state.used + TailnetListener.sessionIdle / .seconds(1))
        }
    }

    var hasSocket: Bool { state.withLock { !$0.open.isEmpty } }
    var lastUsed: Date { state.withLock { $0.used } }

    func use(at now: Date) { state.withLock { $0.used = max($0.used, now) } }

    // Runs `end` when the session ends. False when it has.
    func hold(_ channel: any Channel, _ end: @escaping @Sendable () -> Void) -> Bool {
        state.withLock { state in
            guard !state.isOver else { return false }
            state.open[ObjectIdentifier(channel)] = end
            return true
        }
    }

    func release(_ channel: any Channel, at now: Date) {
        state.withLock { state in
            guard state.open.removeValue(forKey: ObjectIdentifier(channel)) != nil else { return }
            state.used = now
        }
    }

    // False when it had ended.
    @discardableResult
    func end() -> Bool {
        let (isFirst, open) = state.withLock { state in
            defer {
                state.isOver = true
                state.open = [:]
            }
            return (!state.isOver, Array(state.open.values))
        }
        guard isFirst else { return false }
        sockets.update(paired: [])
        for end in open { end() }
        events.close()
        return true
    }
}

// What browsers at the tailnet name hold between requests: WebAuthn challenges, each good once for 2 minutes, and the
// sessions of the `__Host-osm` cookie. They are in the helper's memory alone, and a session ends with its passkey. It
// answers without a wait, because the decision on a WebSocket is made on its connection's loop.
public final class BrowserSessions: Sendable {
    struct Limits: Sendable {
        var challenges = 64
        var sessions = 256
    }

    struct Challenge: Sendable {
        var ticket: String
        var bytes: Data
        // For a new passkey.
        var user: Data
    }

    private struct Asked {
        var bytes: Data
        var end: Date
        // A registration's: the link's code it answers.
        var code: String?
    }

    private struct State {
        var asked: [String: Asked] = [:]
        // By the digest of the cookie.
        var sessions: [String: BrowserSession] = [:]
        var passkeys: [RemoteDeviceID: TailnetPasskey] = [:]
        var sequence: UInt64 = 0
    }

    private let limits: Limits
    private let now: @Sendable () -> Date
    private let make: @Sendable (RemoteDeviceID, _ address: String, Date) -> BrowserSession
    private let reports: RemoteReports
    private let state = Shared(State())

    // `screen` reads the worker's socket behind a view.
    public convenience init(
        service: any DeviceCallService & DeviceScreenOpener, screen: @escaping @Sendable (FileHandle) -> any ViewChannel
    ) {
        self.init(service: service, screens: service, screen: screen)
    }

    init(
        service: any DeviceCallService, screens: any DeviceScreenOpener, limits: Limits = Limits(),
        now: @escaping @Sendable () -> Date = { .now }, screen: @escaping @Sendable (FileHandle) -> any ViewChannel
    ) {
        self.limits = limits
        self.now = now
        reports = RemoteReports(to: service)
        make = { passkey, address, now in
            BrowserSession(
                passkey: passkey, address: address, at: now, sockets: RemoteSockets(screens: screens, channel: screen),
                events: RemoteEvents(service: service))
        }
    }

    static func random(_ count: Int) -> Data {
        SymmetricKey(size: SymmetricKeySize(bitCount: count * 8)).withUnsafeBytes { Data($0) }
    }

    static func digest(_ value: String) -> String {
        Base64URL.encode(Data(SHA256.hash(data: Data(value.utf8))))
    }

    // MARK: - Passkeys

    // osmatesd's passkeys while the page is served: a session whose passkey went ends here.
    func follow(_ passkeys: [TailnetPasskey], sequence: UInt64) {
        let (gone, open) = state.withLock { state in
            state.passkeys = Dictionary(passkeys.map { ($0.id, $0) }) { first, _ in first }
            let known = state.passkeys
            // An osmatesd that started since knows none of the sessions.
            let isAnother = sequence < state.sequence
            state.sequence = sequence
            let gone = Self.take(from: &state) { known[$0.passkey] == nil }
            return (gone, isAnother ? Array(state.sessions.values) : [])
        }
        end(gone)
        for session in open { reports.send(.connected(session.id, session.passkey, address: session.address)) }
    }

    func admit(_ passkey: TailnetPasskey) { state.withLock { $0.passkeys[passkey.id] = passkey } }

    func passkey(credential: Data) -> TailnetPasskey? {
        state.withLock { $0.passkeys.values.first { $0.credential == credential } }
    }

    // MARK: - Challenges

    // The page sends the ticket back with its answer, so a challenge is found before any of the client's data is read.
    func challenge(for code: String? = nil) -> Challenge {
        let now = now()
        let challenge = Challenge(
            ticket: Base64URL.encode(Self.random(16)), bytes: Self.random(WebAuthn.challengeSize),
            user: Self.random(16))
        state.withLock { state in
            state.asked = state.asked.filter { $0.value.end > now }
            if state.asked.count >= limits.challenges,
                let oldest = state.asked.min(by: { $0.value.end < $1.value.end })
            {
                state.asked[oldest.key] = nil
            }
            state.asked[challenge.ticket] = Asked(
                bytes: challenge.bytes, end: now + TailnetListener.challengeLifetime / .seconds(1), code: code)
        }
        return challenge
    }

    // Once: a second answer to the same challenge finds nothing.
    func take(_ ticket: String, code: String? = nil) -> Data? {
        let now = now()
        return state.withLock { state in
            guard let asked = state.asked.removeValue(forKey: ticket), asked.end > now, asked.code == code else {
                return nil
            }
            return asked.bytes
        }
    }

    // MARK: - Sessions

    // The cookie's value is 256 random bits, and only its digest is kept. One more than there may be ends the one used
    // longest ago, one without a socket first.
    func open(_ passkey: RemoteDeviceID, from address: String) -> (cookie: String, session: BrowserSession) {
        sweep()
        let session = make(passkey, address, now())
        let cookie = Base64URL.encode(Self.random(32))
        let crowded = state.withLock { state in
            var crowded: [BrowserSession] = []
            if state.sessions.count >= limits.sessions {
                let idle = state.sessions.filter { !$0.value.hasSocket }
                let oldest = (idle.isEmpty ? state.sessions : idle).min { $0.value.lastUsed < $1.value.lastUsed }
                if let oldest, let gone = state.sessions.removeValue(forKey: oldest.key) { crowded = [gone] }
            }
            state.sessions[Self.digest(cookie)] = session
            return crowded
        }
        end(crowded)
        reports.send(.connected(session.id, passkey, address: address))
        return (cookie, session)
    }

    // The live session of a cookie, which this request keeps.
    func session(_ cookie: String?) -> BrowserSession? {
        guard let cookie, cookie.utf8.count == 43 else { return nil }
        let (key, now) = (Self.digest(cookie), now())
        let (live, gone) = state.withLock { state -> (BrowserSession?, [BrowserSession]) in
            guard let session = state.sessions[key] else { return (nil, []) }
            guard state.passkeys[session.passkey] != nil, session.isLive(at: now) else {
                state.sessions[key] = nil
                return (nil, [session])
            }
            session.use(at: now)
            return (session, [])
        }
        end(gone)
        return live
    }

    func end(_ session: BrowserSession) {
        end(state.withLock { Self.take(from: &$0) { $0 == session } })
    }

    func sweep() {
        let now = now()
        end(state.withLock { Self.take(from: &$0) { !$0.isLive(at: now) } })
    }

    // Until it is cancelled, so that a socket ends with the 12 hours of its session.
    func keepSweeping(every pause: Duration = .seconds(30)) async {
        while (try? await Task.sleep(for: pause)) != nil { sweep() }
    }

    func endAll() {
        end(
            state.withLock { state in
                state.asked = [:]
                return Self.take(from: &state) { _ in true }
            })
    }

    var count: Int { state.withLock { $0.sessions.count } }

    private static func take(from state: inout State, where isGone: (BrowserSession) -> Bool) -> [BrowserSession] {
        let gone = state.sessions.filter { isGone($0.value) }
        for key in gone.keys { state.sessions[key] = nil }
        return Array(gone.values)
    }

    private func end(_ sessions: [BrowserSession]) {
        for session in sessions where session.end() { reports.send(.disconnected(session.id)) }
    }
}
