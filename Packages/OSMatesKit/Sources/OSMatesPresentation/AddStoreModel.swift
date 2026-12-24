import Foundation
import OSMatesApplication
import OSMatesDomain
import Observation

// Add Store…: where the store is and this Mac's own access key, then for an empty store the recovery key it's made
// with, shown before it's sent, or for one with Macs this Mac's request to join (ADR-0260 points 2, 5, 7 and 15).
// The secret and the key leave the model when the sheet closes.
@MainActor
@Observable
public final class AddStoreModel: Identifiable {
    public enum Step: Equatable, Sendable {
        case store
        case needsRecoveryKey(RoamingStoreSummary)
        case created(RoamingStoreSummary)
        case existing(RoamingStoreSummary)
        case requested(RoamingStoreSummary, RoamingSettingsModel.JoinRequest)
    }

    public enum KeyChoice: Hashable, Sendable {
        case new, typed
    }

    public var name = ""
    public var endpoint = ""
    public var region = ""
    public var bucket = ""
    public var prefix = ""
    public var pathStyle = false
    public var accessKeyID = ""
    public var secret = ""
    public var keyChoice = KeyChoice.new
    public var typedKey = ""
    public private(set) var step = Step.store
    public private(set) var problem: (any Error)?
    public private(set) var isSending = false
    // The new recovery key, made once: Try Again sends the same one.
    public private(set) var made: String?
    // A key made here went unused: another Mac made the store meanwhile.
    public private(set) var madeUnused = false
    @ObservationIgnored private var madeSecret: Data?
    @ObservationIgnored private let settings: RoamingSettingsModel

    public init(settings: RoamingSettingsModel) {
        self.settings = settings
    }

    public var isNameValid: Bool {
        RoamingStoreName.isValid(name)
    }

    public var isNameTaken: Bool {
        settings.store(name) != nil
    }

    public var endpointURL: URL? {
        guard let url = URL(string: endpoint.trimmingCharacters(in: .whitespaces)),
            url.scheme == "https" || url.scheme == "http", url.host() != nil
        else { return nil }
        return url
    }

    public var tier: RoamingTier? {
        endpointURL.map(RoamingTier.init(endpoint:))
    }

    public var endpointRefusal: RoamingStoreReason? {
        endpointURL.flatMap { RoamingEndpoint($0).refusal }
    }

    public var location: RoamingStoreLocation? {
        guard let endpointURL, !region.isEmpty, !bucket.isEmpty else { return nil }
        return try? RoamingStoreLocation(
            endpoint: endpointURL, region: region, bucket: bucket, prefix: prefix, pathStyle: pathStyle)
    }

    public var isPrefixValid: Bool {
        (try? RoamingStoreLocation(endpoint: URL(filePath: "/"), region: "r", bucket: "b", prefix: prefix)) != nil
    }

    public var canAdd: Bool {
        isNameValid && !isNameTaken && location != nil && endpointRefusal == nil && !accessKeyID.isEmpty
            && !secret.isEmpty && !isSending
    }

    public var recoveryKey: Data? {
        switch keyChoice {
        case .new: madeSecret
        case .typed: RecoveryKey.secret(fromText: typedKey)
        }
    }

    public var canCreate: Bool {
        recoveryKey != nil && !isSending
    }

    public func add() async {
        guard canAdd else { return }
        await send(recoveryKey: nil)
    }

    public func makeKey() {
        guard madeSecret == nil else { return }
        let secret = RecoveryKey.makeSecret()
        madeSecret = secret
        made = RecoveryKey.text(of: secret)
    }

    public func create() async {
        guard let recoveryKey, !isSending else { return }
        await send(recoveryKey: recoveryKey)
    }

    public func back() {
        step = .store
        problem = nil
    }

    public func askToJoin() async {
        guard case .existing(let summary) = step else { return }
        isSending = true
        defer { isSending = false }
        do {
            switch try await settings.service.roaming(.join(store: summary.name, recoveryKey: nil)) {
            case .join(.requested(_, let thisMac, let fingerprint)):
                step = .requested(
                    summary, RoamingSettingsModel.JoinRequest(thisMac: thisMac, storeFingerprint: fingerprint))
            case .join(.joined):
                step = .created(summary)
            default: break
            }
            problem = nil
        } catch {
            problem = error
        }
        await settings.reload()
    }

    public func close() {
        secret = ""
        typedKey = ""
        made = nil
        madeSecret = nil
    }

    private func send(recoveryKey: Data?) async {
        guard let location else { return }
        isSending = true
        defer { isSending = false }
        let addition = RoamingStoreAddition(name: name, location: location, accessKeyID: accessKeyID)
        do {
            guard
                case .storeAdded(let added) = try await settings.service.roaming(
                    .addStore(addition, secret: secret, recoveryKey: recoveryKey))
            else { return }
            problem = nil
            switch added {
            case .needsRecoveryKey(let summary): step = .needsRecoveryKey(summary)
            case .created(let summary): step = .created(summary)
            case .existing(let summary):
                madeUnused = recoveryKey != nil && keyChoice == .new
                step = .existing(summary)
            }
            await settings.reload()
        } catch {
            problem = error
        }
    }
}
