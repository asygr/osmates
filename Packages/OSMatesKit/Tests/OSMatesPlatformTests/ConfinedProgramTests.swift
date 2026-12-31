import Darwin
import Foundation
import OSMatesExpectations
import Synchronization
import Testing

@testable import OSMatesPlatform

@Suite(.timeLimit(.minutes(1))) struct ConfinedProgramTests {
    private func ending(_ script: String) async throws -> String {
        let errors = Pipe()
        let process = try ConfinedProgram.spawn(
            URL(filePath: "/bin/sh"), ["-c", script], environment: [:],
            descriptors: [STDERR_FILENO: errors.fileHandleForWriting.fileDescriptor])
        try errors.fileHandleForWriting.close()
        let said = Mutex<String?>(nil)
        ConfinedProgram.reap(process, errors: errors.fileHandleForReading) { status in said.withLock { $0 = status } }
        try await eventually { said.withLock { $0 } != nil }
        return try #require(said.withLock { $0 })
    }

    @Test func aProgramThatFailsSaysWhatItWroteToStandardError() async throws {
        #expect(try await ending("echo 'the frame socket: closed' >&2; exit 1") == "status 1: the frame socket: closed")
        #expect(try await ending("exit 0") == "status 0")
    }

    @Test func longWordsKeepTheirStart() async throws {
        let said = try await ending("echo 'panic: first' >&2; head -c 200000 /dev/zero | tr '\\0' x >&2; exit 2")
        #expect(said.hasPrefix("status 2: panic: first"))
        #expect(said.count < 1100)
    }
}
