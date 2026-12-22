import Foundation
import OSMatesApplication
import OSMatesDomain

// Roaming stores on the S3 client (ADR-0260 points 2, 3 and 26).
public struct S3RoamingStores: RoamingStoreConnector {
    private let configuration: URLSessionConfiguration
    private let userAgent: String
    private let backoff: Duration
    private let exchange: S3Client.Exchange?

    public init(
        configuration: URLSessionConfiguration = .ephemeral, userAgent: String = "OSMates",
        backoff: Duration = .seconds(1)
    ) {
        self.init(configuration: configuration, userAgent: userAgent, backoff: backoff, exchange: nil)
    }

    init(
        configuration: URLSessionConfiguration = .ephemeral, userAgent: String = "OSMates", backoff: Duration,
        exchange: S3Client.Exchange?
    ) {
        self.configuration = configuration
        self.userAgent = userAgent
        self.backoff = backoff
        self.exchange = exchange
    }

    public func store(at location: RoamingStoreLocation, name: String, credential: RoamingCredential) throws
        -> any RoamingStore
    {
        let bucket = S3Bucket(
            endpoint: location.endpoint, region: location.region, name: location.bucket,
            addressing: location.pathStyle ? .path : .virtualHosted)
        do {
            let client = try S3Client(
                bucket: bucket,
                credential: S3Credential(accessKeyID: credential.accessKeyID, secret: credential.secret),
                configuration: configuration, userAgent: userAgent, backoff: backoff, exchange: exchange)
            return S3RoamingStore(client: client, prefix: location.prefix, name: name)
        } catch {
            throw S3RoamingStore.problem(error, store: name)
        }
    }
}

final class S3RoamingStore: RoamingStore {
    private let client: S3Client
    private let prefix: String
    private let name: String

    init(client: S3Client, prefix: String, name: String) {
        self.client = client
        self.prefix = prefix.isEmpty ? "" : prefix + "/"
        self.name = name
    }

    func get(_ key: String, limit: Int) async throws -> RoamingObject? {
        try await mapped(reading: key) {
            switch try await client.get(prefix + key, limit: limit) {
            case .found(let object): RoamingObject(data: object.data, etag: object.etag)
            case .withheld(let etag, let reason): RoamingObject(withheld: reason, etag: etag)
            case .missing, .preconditionFailed: nil
            }
        }
    }

    func head(_ key: String) async throws -> String? {
        try await mapped(reading: key) { try await client.head(prefix + key)?.etag }
    }

    func create(_ key: String, _ data: Data) async throws -> RoamingCreate {
        try await mapped {
            switch try await client.create(prefix + key, data) {
            case .written(let etag): .created(etag: etag)
            case .exists: .exists
            case .conflict: throw conflict
            }
        }
    }

    func replace(_ key: String, _ data: Data, ifMatch etag: String) async throws -> RoamingReplace {
        try await mapped {
            switch try await client.replace(prefix + key, data, ifMatch: etag) {
            case .written(let etag): .replaced(etag: etag)
            case .preconditionFailed: .preconditionFailed
            case .missing: .missing
            case .conflict: throw conflict
            }
        }
    }

    func delete(_ key: String) async throws {
        try await mapped { try await client.delete(prefix + key) }
    }

    func list(_ relative: String) async throws -> [RoamingListedObject] {
        try await mapped {
            try await client.objects(prefix: prefix + relative).compactMap { object in
                // One that no request can name is none of the store's.
                guard (try? S3Bucket.check(key: object.key)) != nil else { return nil }
                return RoamingListedObject(key: self.relative(object.key), etag: object.etag, size: object.size)
            }
        }
    }

    func folders(_ relative: String) async throws -> [String] {
        try await mapped {
            try await client.folders(prefix: prefix + relative).map { self.relative($0) }
        }
    }

    // By bytes: a mark after the prefix's slash would make one character with it.
    private func relative(_ key: String) -> String {
        String(decoding: key.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
    }

    func isPublic(_ key: String) async throws -> Bool {
        try await mapped { try await client.isPublic(prefix + key) }
    }

    private var conflict: ServiceError {
        .roaming(.storeUnavailable(store: name, reason: "writes to one object kept conflicting"))
    }

    private func mapped<T>(reading key: String? = nil, _ call: () async throws -> T) async throws -> T {
        do {
            return try await call()
        } catch let error as ServiceError {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch {
            throw Self.problem(error, store: name, reading: key)
        }
    }

    // A refusal keeps the provider's code, and names the object a read asked for: one encrypted with a key of its
    // writer's is refused as anything else is. A 429 or a 5xx but 501 at the last attempt, and a connection that
    // failed, leave a write unresolved. What the client found wrong with an answer is the problem's detail.
    static func problem(_ error: any Error, store: String, reading key: String? = nil) -> ServiceError {
        switch error as? S3Error {
        case .refused(let status, let code, let message)?:
            status == 429 || ((500...599).contains(status) && status != 501)
                ? .roaming(
                    .storeUnavailable(
                        store: store,
                        reason: status == 429 ? "it is slowing this Mac's requests down" : "its provider failed it",
                        detail: ["HTTP \(status)", code].filter { !$0.isEmpty }.joined(separator: ", ")))
                : .roaming(.storeRefused(store: store, status: status, code: code, reason: message, key: key))
        case .unreachable(let reason)?:
            .roaming(.storeUnavailable(store: store, reason: reason))
        case .unexpectedAnswer(let status, let reason)? where (200..<300).contains(status):
            .roaming(.storeDamaged(store: store, reason: "an answer of it can't be used", detail: reason))
        case .unexpectedAnswer(let status, let reason)?:
            .roaming(.storeRefused(store: store, status: status, code: "", reason: "", key: key, detail: reason))
        case .withheld(_, let reason)?:
            .roaming(.storeDamaged(store: store, reason: key.map { "\($0) \(reason)" } ?? "an object of it \(reason)"))
        case .insecure?:
            .roaming(.storeRefused(store: store, status: nil, code: "", reason: "plain HTTP goes only to this Mac"))
        case .invalidBucket(let reason)?, .invalidKey(let reason)?:
            .roaming(.storeRefused(store: store, status: nil, code: "", reason: reason))
        case nil:
            .roaming(.storeUnavailable(store: store, reason: String(describing: error)))
        }
    }
}
