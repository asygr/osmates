import CryptoKit
import Foundation
import OSMatesDomain
import os

// One bucket of an S3-compatible store through Foundation's URLSession, which takes the Mac's proxies and trust
// settings, each request signed with Signature Version 4 and its body's SHA-256 (ADR-0260 point 3).
final class S3Client: Sendable {
    static let attempts = 4
    static let errorBodyLimit = 64 << 10
    // A ListObjectsV2 page holds up to 1,000 keys of up to 1,024 bytes.
    static let listLimit = 8 << 20
    private static let logger = Logger(subsystem: "com.osmates.OSMates", category: "images")

    let bucket: S3Bucket
    // One request to its bounded answer: a URLSession's, or a test's own bucket without one.
    typealias Exchange = @Sendable (URLRequest, BoundedExchange) async throws -> (Data, HTTPURLResponse)

    private let signer: SignatureV4
    private let session: URLSession?
    private let exchange: Exchange
    private let userAgent: String
    private let backoff: Duration
    private let mostPages: Int

    // `mostPages` of one listing: about four million keys at a thousand a page, past the chunks of one machine on its
    // largest disk. Listings that reach across machines list their prefixes instead.
    init(
        bucket: S3Bucket, credential: S3Credential, configuration: URLSessionConfiguration = .ephemeral,
        userAgent: String = "OSMates", backoff: Duration = .seconds(1), mostPages: Int = 4096,
        exchange: Exchange? = nil
    ) throws {
        try bucket.check()
        self.bucket = bucket
        self.userAgent = userAgent
        self.backoff = backoff
        self.mostPages = mostPages
        signer = SignatureV4(credential: credential, region: bucket.region, service: "s3")
        if let exchange {
            session = nil
            self.exchange = exchange
            return
        }
        // No credential store, cookies or cache: the signature goes only as a request's own header.
        let configuration = configuration.copy() as? URLSessionConfiguration ?? .ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration)
        self.session = session
        self.exchange = { request, bounds in try await bounds.run(request, in: session) }
    }

    deinit {
        session?.finishTasksAndInvalidate()
    }

    // MARK: - Objects

    // Written only where no object is.
    func create(_ key: String, _ data: Data) async throws -> S3Create {
        let (body, response) = try await put(key, data, condition: (name: "If-None-Match", value: "*"))
        switch response.statusCode {
        case 200..<300: return .written(etag: try Self.etag(of: response))
        case 412: return .exists
        case 409: return .conflict
        default: throw Self.failure(body, response)
        }
    }

    // Written only over the object with this ETag, as the store gave it, quotes included.
    func replace(_ key: String, _ data: Data, ifMatch etag: String) async throws -> S3Replace {
        let (body, response) = try await put(key, data, condition: (name: "If-Match", value: etag))
        switch response.statusCode {
        case 200..<300: return .written(etag: try Self.etag(of: response))
        case 412: return .preconditionFailed
        case 404 where !Self.isBucketMissing(body): return .missing
        case 409: return .conflict
        default: throw Self.failure(body, response)
        }
    }

    // The condition is RFC 9110's own header, signed with the request.
    private func put(_ key: String, _ data: Data, condition: (name: String, value: String)) async throws
        -> (Data, HTTPURLResponse)
    {
        try await send(
            "PUT", key: key, headers: ["Content-Type": "application/octet-stream", condition.name: condition.value],
            body: data, limit: Self.errorBodyLimit, retrying: [409])
    }

    // One whose GET gives no ETag is listed for it, then read again: a good object put there meanwhile is read, never
    // taken for the one withheld.
    func get(_ key: String, ifMatch etag: String? = nil, limit: Int) async throws -> S3Read {
        var listed: String?
        while true {
            do {
                return try await read(key, ifMatch: etag, limit: limit)
            } catch S3Error.withheld(let answered, let reason) {
                if let etag = answered ?? listed { return .withheld(etag: etag, reason: reason) }
                guard let found = try await list(prefix: key, maxKeys: 1).objects.first, found.key == key else {
                    return .missing
                }
                listed = found.etag
            }
        }
    }

    private func read(_ key: String, ifMatch etag: String?, limit: Int) async throws -> S3Read {
        let (body, response) = try await send(
            "GET", key: key, headers: etag.map { ["If-Match": $0] } ?? [:], limit: limit)
        switch response.statusCode {
        case 200:
            return .found(S3Object(data: body, etag: try Self.etag(of: response)))
        case 404 where !Self.isBucketMissing(body):
            return .missing
        case 412:
            return .preconditionFailed
        default:
            let failure = Self.failure(body, response)
            // GetObject's error for an object in an archive storage class.
            if case .refused(403, "InvalidObjectState", _) = failure {
                throw S3Error.withheld(etag: nil, reason: "is archived")
            }
            throw failure
        }
    }

    // Nil when the key holds no object. A HEAD's error has no body, so a missing bucket is a missing key here.
    func head(_ key: String) async throws -> S3ObjectInfo? {
        let (body, response) = try await send("HEAD", key: key, limit: 0)
        switch response.statusCode {
        case 200:
            guard let size = response.value(forHTTPHeaderField: "Content-Length").flatMap(UInt64.init) else {
                throw S3Error.unexpectedAnswer(status: 200, reason: "its answer to a HEAD has no Content-Length")
            }
            return S3ObjectInfo(etag: try Self.etag(of: response), size: size)
        case 404:
            return nil
        default:
            throw Self.failure(body, response)
        }
    }

    // S3 answers 204 whether or not the key held an object; a provider's 404 for a missing key is the same.
    func delete(_ key: String) async throws {
        let (body, response) = try await send("DELETE", key: key, limit: Self.errorBodyLimit)
        switch response.statusCode {
        case 200..<300: return
        case 404 where !Self.isBucketMissing(body): return
        default: throw Self.failure(body, response)
        }
    }

    // An unsigned GET, which only a bucket open to anyone answers: step 10 of the write probe (ADR-0260 point 4).
    func isPublic(_ key: String) async throws -> Bool {
        let (body, response) = try await send("GET", key: key, limit: Self.errorBodyLimit, signed: false)
        switch response.statusCode {
        case 200..<300: return true
        case 400..<500: return false
        default: throw Self.failure(body, response)
        }
    }

    // MARK: - Listing

    // One ListObjectsV2 page of the keys under `prefix`, in UTF-8 order, from the token of the page before; with a
    // `delimiter`, the keys past it under one common prefix each.
    func list(prefix: String, after token: String? = nil, maxKeys: Int? = nil, delimiter: String? = nil) async throws
        -> S3ListPage
    {
        // A key may hold a character XML 1.0 doesn't take, which fails the whole page unless the keys are encoded.
        var query = [(name: "list-type", value: "2"), (name: "encoding-type", value: "url")]
        if !prefix.isEmpty {
            query.append((name: "prefix", value: prefix))
        }
        if let delimiter {
            query.append((name: "delimiter", value: delimiter))
        }
        if let token {
            query.append((name: "continuation-token", value: token))
        }
        if let maxKeys {
            query.append((name: "max-keys", value: String(maxKeys)))
        }
        let (body, response) = try await send("GET", key: nil, query: query, limit: Self.listLimit)
        guard response.statusCode == 200 else { throw Self.failure(body, response) }
        return try S3XML.listPage(body, prefix: prefix)
    }

    func objects(prefix: String) async throws -> [S3ListedObject] {
        try await pages(prefix: prefix, delimiter: nil).objects
    }

    // The prefixes one level below `prefix`, each ending in `/`.
    func folders(prefix: String) async throws -> [String] {
        try await pages(prefix: prefix, delimiter: "/").prefixes
    }

    // Every page, `mostPages` at most: a token the store already gave would go round for ever, and new ones without
    // end would fill memory, so both are refused.
    private func pages(prefix: String, delimiter: String?) async throws -> S3ListPage {
        var all = S3ListPage(objects: [])
        var tokens: Set<String> = []
        var pages = 0
        var token: String?
        repeat {
            guard pages < mostPages else {
                throw S3Error.unexpectedAnswer(status: 200, reason: "its list went on past \(mostPages) pages")
            }
            pages += 1
            let page = try await list(prefix: prefix, after: token, delimiter: delimiter)
            all.objects += page.objects
            all.prefixes += page.prefixes
            token = page.next
            if let token, !tokens.insert(token).inserted {
                throw S3Error.unexpectedAnswer(status: 200, reason: "its list gave the same continuation token twice")
            }
        } while token != nil
        return all
    }

    // MARK: - Requests

    // A failed connection, a 429, a 5xx and a PUT's 409 are sent again, signed again with the same body and condition:
    // a conditional write whose answer was lost then ends in 200 or 412, never over a change it didn't see.
    private func send(
        _ method: String, key: String?, query: [(name: String, value: String)] = [], headers: [String: String] = [:],
        body: Data? = nil, limit: Int, retrying statuses: Set<Int> = [], signed: Bool = true
    ) async throws -> (Data, HTTPURLResponse) {
        let target = try bucket.target(for: key, query: query)
        let payloadHash = SHA256.hash(data: body ?? Data()).hexText
        var attempt = 1
        while true {
            var request = URLRequest(url: target.url)
            request.httpMethod = method
            request.httpBody = body
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            for (field, value) in headers {
                request.setValue(value, forHTTPHeaderField: field)
            }
            if signed {
                sign(&request, target: target, query: query, headers: headers, payloadHash: payloadHash)
            }

            let answer: (Data, HTTPURLResponse)
            do {
                answer = try await exchange(request, Self.bounds(limit: limit))
            } catch let error as S3Error {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError
                where key != nil && [.cannotDecodeRawData, .cannotDecodeContentData].contains(error.code)
            {
                // The Content-Encoding its writer gave the object.
                throw S3Error.withheld(etag: nil, reason: "doesn't decode")
            } catch {
                guard attempt < Self.attempts else { throw S3Error.unreachable(Self.reason(error)) }
                Self.logger.notice(
                    "\(method, privacy: .public) \(target.path) failed: \(Self.reason(error), privacy: .public)")
                try await wait(attempt)
                attempt += 1
                continue
            }
            let status = answer.1.statusCode
            // A 501 names a header the store doesn't implement, which no retry changes.
            let isTransient = status == 429 || ((500...599).contains(status) && status != 501)
            guard attempt < Self.attempts, isTransient || statuses.contains(status) else { return answer }
            Self.logger.notice("\(method, privacy: .public) \(target.path) answered \(status, privacy: .public)")
            try await wait(attempt)
            attempt += 1
        }
    }

    // Signed at each attempt, so a resend carries a fresh x-amz-date.
    private func sign(
        _ request: inout URLRequest, target: (url: URL, path: String, host: String),
        query: [(name: String, value: String)], headers: [String: String], payloadHash: String
    ) {
        let fields = [(name: "Host", value: target.host), (name: "x-amz-content-sha256", value: payloadHash)]
        let signed = signer.sign(
            request.httpMethod ?? "GET", path: target.path, query: query,
            headers: fields + headers.map { ($0.key, $0.value) }, payloadHash: payloadHash, at: .now)
        request.setValue(payloadHash, forHTTPHeaderField: "x-amz-content-sha256")
        for (field, value) in signed.headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.setValue(signed.authorization, forHTTPHeaderField: "Authorization")
    }

    // A redirect is never followed: the signature covers the host, and the next host would get the request's
    // Authorization (ADR-0260 point 3).
    private static func bounds(limit: Int) -> BoundedExchange {
        BoundedExchange(
            limit: limit, errorLimit: errorBodyLimit, redirect: { _ in nil },
            overflow: { response, bound in
                guard response.statusCode == 200, let etag = try? etag(of: response) else {
                    return S3Error.unexpectedAnswer(
                        status: response.statusCode, reason: "it sent more than \(bound) bytes")
                }
                return S3Error.withheld(etag: etag, reason: "is larger than \(bound) bytes")
            })
    }

    private func wait(_ attempt: Int) async throws {
        try await Task.sleep(for: backoff * (1 << min(attempt - 1, 4)))
    }

    private static func reason(_ error: any Error) -> String {
        (error as? URLError)?.localizedDescription ?? String(describing: error)
    }

    private static func etag(of response: HTTPURLResponse) throws -> String {
        guard let etag = response.value(forHTTPHeaderField: "ETag"), !etag.isEmpty else {
            throw S3Error.unexpectedAnswer(status: response.statusCode, reason: "its answer has no ETag")
        }
        return etag
    }

    // A 404 for the bucket is the store's refusal, not an answer about the key.
    private static func isBucketMissing(_ body: Data) -> Bool {
        S3XML.error(in: body)?.code == "NoSuchBucket"
    }

    private static func failure(_ body: Data, _ response: HTTPURLResponse) -> S3Error {
        let error = S3XML.error(in: body)
        return .refused(status: response.statusCode, code: error?.code ?? "", message: error?.message ?? "")
    }
}
