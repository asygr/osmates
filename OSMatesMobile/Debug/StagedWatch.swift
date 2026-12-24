#if DEBUG
    import CryptoKit
    import Foundation
    import OSMatesMobileApplication
    import OSMatesMobileDomain
    import OSMatesMobilePresentation

    // Every state of the Apple Watch that comes with the iPhone.
    extension StagedScene {
        var watchLink: (any WatchLinking)? {
            switch self {
            case .watchNone: StagedWatchLink(state: .noWatch)
            case .watchNoApp: StagedWatchLink(state: .noApp)
            case .watchNotOpened: StagedWatchLink(state: .notOpened)
            case .watchReady, .watchOn, .watchMacAway: StagedWatchLink(state: .ready(Self.watch))
            default: nil
            }
        }

        private static let watch = WatchIntroduction(
            id: "staged-watch", name: "Apple Watch", tlsKey: key(), answerKey: key(), sealingKey: key())

        private static func key() -> Data { P256.Signing.PrivateKey().publicKey.x963Representation }

        @MainActor func openWatch(_ navigation: Navigation, _ app: AppModel) async {
            navigation.tab = .settings
            navigation[pagesOf: .settings] = [.watch]
            guard self == .watchOn else { return }
            while app.library.macs.first?.isCurrent != true || app.watch?.state.link != .ready(Self.watch) {
                guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return }
            }
            if let mac = app.library.macs.first { await app.watch?.set(true, on: mac.id, reason: "") }
        }

        private actor StagedWatchLink: WatchLinking {
            let state: WatchLinkState
            private var macs: WatchMacs?

            init(state: WatchLinkState) { self.state = state }

            nonisolated func states() -> AsyncStream<WatchLinkState> {
                AsyncStream { stream in stream.yield(state) }
            }
            func sent() -> WatchMacs? { macs }
            func send(_ macs: WatchMacs) { self.macs = macs }
        }
    }
#endif
