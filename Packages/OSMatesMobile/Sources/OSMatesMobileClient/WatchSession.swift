#if canImport(WatchConnectivity)
    import Foundation
    import OSMatesMobileApplication
    import OSMatesMobileDomain
    import Synchronization
    import WatchConnectivity

    // Each side's context stands until its next one, and the system brings it over when both can be reached.
    private enum Context {
        static let watch = "watch"
        static let macs = "macs"

        static func read<Value: Decodable>(_ type: Value.Type, _ key: String, in context: [String: Any]) -> Value? {
            (context[key] as? Data).flatMap { try? JSONDecoder().decode(type, from: $0) }
        }

        static func send(_ value: some Encodable, as key: String) throws {
            try WCSession.default.updateApplicationContext([key: try JSONEncoder().encode(value)])
        }
    }

    #if os(iOS)
        public final class WatchSession: NSObject, WatchLinking, WCSessionDelegate {
            private let watchers = Mutex<[UUID: AsyncStream<WatchLinkState>.Continuation]>([:])

            public override init() {
                super.init()
                guard WCSession.isSupported() else { return }
                WCSession.default.delegate = self
                WCSession.default.activate()
            }

            private var state: WatchLinkState {
                guard WCSession.isSupported() else { return .noWatch }
                let session = WCSession.default
                guard session.activationState == .activated, session.isPaired else { return .noWatch }
                guard session.isWatchAppInstalled else { return .noApp }
                return Context.read(WatchIntroduction.self, Context.watch, in: session.receivedApplicationContext)
                    .map { .ready($0) } ?? .notOpened
            }

            public func states() -> AsyncStream<WatchLinkState> {
                let id = UUID()
                let (states, state) = AsyncStream.makeStream(
                    of: WatchLinkState.self, bufferingPolicy: .bufferingNewest(1))
                watchers.withLock { $0[id] = state }
                state.onTermination = { [weak self] _ in self?.watchers.withLock { _ = $0.removeValue(forKey: id) } }
                state.yield(self.state)
                return states
            }

            public func sent() async -> WatchMacs? {
                Context.read(WatchMacs.self, Context.macs, in: WCSession.default.applicationContext)
            }

            public func send(_ macs: WatchMacs) async throws { try Context.send(macs, as: Context.macs) }

            private func changed() {
                let state = state
                for watcher in watchers.withLock({ Array($0.values) }) { watcher.yield(state) }
            }

            public func session(
                _ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?
            ) { changed() }
            public func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) { changed() }
            public func sessionWatchStateDidChange(_ session: WCSession) { changed() }
            public func sessionDidBecomeInactive(_ session: WCSession) {}
            // The person wears another Watch now.
            public func sessionDidDeactivate(_ session: WCSession) { session.activate() }
        }
    #else
        public final class PhoneSession: NSObject, PhoneLinking, WCSessionDelegate {
            private struct State {
                var watch: WatchIntroduction?
                var macs: AsyncStream<WatchMacs>.Continuation?
            }

            private let state = Mutex(State())

            public override init() {
                super.init()
                WCSession.default.delegate = self
                WCSession.default.activate()
            }

            public func introduce(_ watch: WatchIntroduction) async throws {
                state.withLock { $0.watch = watch }
                try introduceNow()
            }

            private func introduceNow() throws {
                guard WCSession.default.activationState == .activated, let watch = state.withLock({ $0.watch }),
                    Context.read(WatchIntroduction.self, Context.watch, in: WCSession.default.applicationContext)
                        != watch
                else { return }
                try Context.send(watch, as: Context.watch)
            }

            public func macs() -> AsyncStream<WatchMacs> {
                let (macs, mac) = AsyncStream.makeStream(of: WatchMacs.self, bufferingPolicy: .bufferingNewest(1))
                state.withLock { $0.macs = mac }
                received()
                return macs
            }

            private func received() {
                guard WCSession.default.activationState == .activated,
                    let macs = Context.read(
                        WatchMacs.self, Context.macs, in: WCSession.default.receivedApplicationContext)
                else { return }
                state.withLock { $0.macs }?.yield(macs)
            }

            public func session(
                _ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?
            ) {
                try? introduceNow()
                received()
            }
            public func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
                received()
            }
        }
    #endif
#endif
