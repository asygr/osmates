import ArgumentParser
import Darwin
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesMacClient
import OSMatesMobileDomain
import OSMatesPlatform
import OSMatesXPC

// `osmates mcp --mac` (ADR-0279).
enum RemoteMCP {
    static func run(mac: String, profile: AgentProfile) async throws {
        // Only a person at the other Mac gives an agent from here more than that.
        guard profile == .full || profile == .readOnly else {
            throw ValidationError(
                "--profile doesn't work with --mac. Give the agent its tools on the other Mac, in Permissions.")
        }
        let socket = try await makeService().connect(.agent(mac: mac))
        let lines = AgentLines(LineSocket(socket, limit: AgentLines.longest))
        let isDone: Bool
        do throws(MacFailure) {
            isDone = try await lines.run(input: StandardInputLines().lines) { line in
                // An agent that quit reads no more; the end of its input then ends this.
                try? FileHandle.standardOutput.write(contentsOf: line + Data("\n".utf8))
            }
        } catch {
            throw ServiceError.remoteUnavailable(error.reason(mac))
        }
        guard isDone else { throw ServiceError.remoteUnavailable("the connection to \(mac) ended") }
    }
}

// Standard input's lines, read as they come; the agent's process holds the other end.
final class StandardInputLines: Sendable {
    let lines: AsyncStream<Data>

    init() {
        let (lines, continuation) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded)
        self.lines = lines
        Thread.detachNewThread {
            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 64 << 10)
            while true {
                let count = chunk.withUnsafeMutableBytes { read(STDIN_FILENO, $0.baseAddress, $0.count) }
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { break }
                buffer.append(contentsOf: chunk.prefix(count))
                while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                    let line = Data(buffer[buffer.startIndex..<newline])
                    buffer = Data(buffer[buffer.index(after: newline)...])
                    if !line.isEmpty {
                        continuation.yield(line)
                    }
                }
            }
            if !buffer.isEmpty {
                continuation.yield(buffer)
            }
            continuation.finish()
        }
    }
}
