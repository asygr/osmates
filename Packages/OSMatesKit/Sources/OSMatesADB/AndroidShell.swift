import Foundation
import OSMatesApplication
import OSMatesDomain

// Short commands of the adapter's own, run by Android's sh as its shell user.
struct AndroidShell: Sendable {
    struct Result: Sendable {
        var output = Data()
        var error = Data()
        var status: UInt8 = 0

        var words: String { AndroidShell.words(error, status: status) }
    }

    static let maximumOutput = 64 * 1024
    static let maximumError = 16 * 1024

    let connection: ADBConnection
    let deadline: GuestDeadline
    let replyTimeout: Duration

    // The guest's words, which reach terminals and models.
    static func words(_ error: Data, status: UInt8) -> String {
        let text = String(decoding: error.prefix(maximumError), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "Android answered with exit code \(status) and no reason." }
        return GuestText.cut(GuestText.escaped(text), maximumBytes: GuestText.maximumLength).text
    }

    func open(_ script: String) async throws -> ADBStream {
        do {
            return try await connection.open("shell,v2,raw:" + script)
        } catch ADBStreamError.refused {
            throw ServiceError.guestRequestFailed("Android's adbd refused to start a program.")
        }
    }

    // The whole output, which may take `limit` bytes; more closes the stream and fails.
    func run(
        _ script: String, input: Data = Data(), limit: Int = maximumOutput, within timeout: Duration? = nil
    ) async throws -> Result {
        let timeout = timeout ?? replyTimeout
        return try await deadline.within(
            timeout, orThrow: .guestRequestFailed("Android didn't answer within \(timeout).")
        ) {
            let stream = try await open(script)
            async let sent: Void = send(input, to: stream)
            let result = try await collect(from: stream, limit: limit)
            // A program that ended without reading all of it closed the stream.
            _ = try? await sent
            return result
        }
    }

    // As `run`, but a program that fails is the request's failure.
    func succeed(
        _ script: String, input: Data = Data(), limit: Int = maximumOutput, within timeout: Duration? = nil
    ) async throws -> Data {
        let result = try await run(script, input: input, limit: limit, within: timeout)
        guard result.status == 0 else { throw ServiceError.guestRequestFailed(result.words) }
        return result.output
    }

    private func send(_ input: Data, to stream: ADBStream) async throws {
        var rest = input[...]
        while !rest.isEmpty {
            let piece = Data(rest.prefix(stream.largestWrite - 5))
            try await stream.write(ADBShellReader.input(piece))
            rest = rest.dropFirst(piece.count)
        }
        try await stream.write(ADBShellReader.closeInput)
    }

    private func collect(from stream: ADBStream, limit: Int) async throws -> Result {
        var reader = ADBShellReader()
        var result = Result()
        do {
            while let data = try await stream.read() {
                for event in try reader.read(data) {
                    switch event {
                    case .output(let bytes):
                        guard result.output.count + bytes.count <= limit else {
                            throw ServiceError.guestRequestFailed("Android answered with more than \(limit) bytes.")
                        }
                        result.output.append(bytes)
                    case .error(let bytes):
                        result.error.append(bytes.prefix(Self.maximumError - result.error.count))
                    case .exit(let status):
                        result.status = status
                        return result
                    }
                }
            }
        } catch let error as ADBProtocolError {
            throw connection.violation(error.words)
        }
        throw ServiceError.guestRequestFailed("Android ended a command without its exit code.")
    }
}
