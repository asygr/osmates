import CryptoKit
import Foundation
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesScreenViewer
import Synchronization

// One connection to a Mac: TLS 1.3 with this device's key, and the Mac's key or nothing.
final class PinnedSession: NSObject, URLSessionDelegate, Sendable {
    // The Mac sends a heartbeat every 10 s, and this counts the silence.
    static let idleTimeout: TimeInterval = 30

    private struct State {
        // Without one the first key seen is kept, until the person compared the digits.
        var pin: KeyPin?
        var seen: P256.Signing.PublicKey?
        var isOther = false
        var session: URLSession?
        // Requests being sent. The session goes with the last one.
        var users = 0
        var isClosed = false
    }

    private let identity: TLSIdentity
    private let state: Mutex<State>

    init(identity: TLSIdentity, pin: KeyPin?) {
        self.identity = identity
        state = Mutex(State(pin: pin))
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv13
        configuration.timeoutIntervalForRequest = Self.idleTimeout
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        // A proxy can't open the connection, and most don't know the way to a Mac at home.
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        state.withLock { $0.session = session }
    }

    // A new task on an invalidated session raises an Objective-C exception, so the session lives until no request is
    // being sent.
    func use<Value>(_ body: (URLSession) async throws -> Value) async throws -> Value {
        let session = state.withLock { state -> URLSession? in
            guard !state.isClosed else { return nil }
            state.users += 1
            return state.session
        }
        guard let session else { throw MacFailure.unreachable }
        defer {
            let isLast = state.withLock { state in
                state.users -= 1
                return state.isClosed && state.users == 0
            }
            if isLast { session.invalidateAndCancel() }
        }
        return try await body(session)
    }

    func socket(
        _ path: String, _ subprotocol: String, at address: MacAddress
    ) async throws -> any ScreenChannel {
        guard path.hasPrefix("/"), let url = URL(string: "wss://\(address.text)\(path)"),
            url.host() == URL(string: "wss://\(address.text)")?.host()
        else { throw MacFailure.unreachable }
        return try await use { WebSocketChannel(session: $0, url: url, subprotocol: subprotocol) }
    }

    func close() {
        let (session, isFree) = state.withLock { state in
            state.isClosed = true
            defer { state.session = nil }
            return (state.session, state.users == 0)
        }
        guard let session else { return }
        if isFree {
            session.invalidateAndCancel()
        } else {
            session.getAllTasks { tasks in for task in tasks { task.cancel() } }
        }
    }

    // The Mac's key, if it came and was the right one.
    var macKey: P256.Signing.PublicKey? { state.withLock { $0.isOther ? nil : $0.seen } }
    var sawOtherKey: Bool { state.withLock { $0.isOther } }

    private func accepts(_ key: P256.Signing.PublicKey) -> Bool {
        let pin = KeyPin(key)
        return state.withLock { state in
            guard state.pin == nil || state.pin == pin else {
                state.isOther = true
                return false
            }
            state.pin = pin
            state.seen = key
            return true
        }
    }

    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        switch challenge.protectionSpace.authenticationMethod {
        case NSURLAuthenticationMethodServerTrust:
            guard let trust = challenge.protectionSpace.serverTrust,
                let certificate = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
                let key = TLSIdentity.publicKey(of: certificate), accepts(key)
            else { return (.cancelAuthenticationChallenge, nil) }
            return (.useCredential, URLCredential(trust: trust))
        case NSURLAuthenticationMethodClientCertificate:
            return (
                .useCredential, URLCredential(identity: identity.identity, certificates: nil, persistence: .none)
            )
        default: return (.cancelAuthenticationChallenge, nil)
        }
    }
}

extension KeyPin {
    public init(_ key: P256.Signing.PublicKey) {
        self.init(sha256: Data(SHA256.hash(data: key.derRepresentation)))
    }
}
