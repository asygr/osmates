import Foundation
import OSMatesDomain

// Folders (ADR-0032), the clipboard's files (ADR-0045) and Android's APK files move this way. The guest's helper ends
// with the transfer; a followed one is released once the agent answers (ADR-0071).
public enum GuestArchiveStream {
    // `failure` begins the error when the guest's program does not take the archive. Returns the bytes sent.
    public static func send(
        _ archive: any HostByteSource, to channel: some GuestProcessChannel, failure: String,
        progress: (UInt64) async -> Void
    ) async throws -> UInt64 {
        var sent: UInt64 = 0
        let exit: GuestProcessState
        let said: Data
        do {
            (said, exit) = try await channel.killingOnCancel {
                async let complaints = collect(.standardError, of: channel)
                async let output = collect(.standardOutput, of: channel)
                try await channel.sendInput {
                    try Task.checkCancellation()
                    guard let data = try await archive.read(upTo: GuestFile.maximumChunk) else { return nil }
                    sent += UInt64(data.count)
                    await progress(sent)
                    return data
                }
                // Android's package manager gives its reason on either.
                let said = try await (complaints, output)
                return (said.0.isEmpty ? said.1 : said.0, try await channel.waitForExit())
            }
            // A guest that stopped reading leaves the Mac's tar with a write error, which says less than the guest.
            if exit.exitCode == 0 {
                _ = try await archive.finish()
            } else {
                await archive.cancel()
            }
            await channel.releaseWhenAnswered()
        } catch {
            await archive.cancel()
            await channel.releaseWhenAnswered()
            throw error
        }
        guard exit.exitCode == 0 else {
            throw refusal(failure, said: said, exit)
        }
        return sent
    }

    // Past `limit` bytes the guest's tar is killed and nothing is kept. Returns the bytes received.
    public static func receive(
        into sink: any HostByteSink, from channel: some GuestProcessChannel, limit: UInt64 = .max, failure: String,
        progress: (UInt64) async -> Void
    ) async throws -> UInt64 {
        var received: UInt64 = 0
        let exit: GuestProcessState
        let errors: Data
        do {
            (errors, exit) = try await channel.killingOnCancel {
                async let complaints = collect(.standardError, of: channel)
                try await channel.receiveOutput(.standardOutput) { data in
                    received += UInt64(data.count)
                    guard received <= limit else {
                        // Its streams end once it is killed, which ends the wait for its complaints.
                        try? await channel.signal(.kill)
                        throw ServiceError.guestRequestFailed("\(failure): the archive passed \(limit) bytes")
                    }
                    try await sink.write(data)
                    await progress(received)
                }
                return (try await complaints, try await channel.waitForExit())
            }
            await channel.releaseWhenAnswered()
            try Task.checkCancellation()
        } catch {
            await sink.cancel()
            await channel.releaseWhenAnswered()
            throw error
        }
        guard exit.exitCode == 0 else {
            await sink.cancel()
            throw refusal(failure, said: errors, exit)
        }
        _ = try await sink.finish()
        return received
    }

    private static func refusal(_ failure: String, said: Data, _ exit: GuestProcessState) -> ServiceError {
        let reason = String(decoding: said, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let ending = exit.exitCode.map { "exit status \($0)" } ?? "it was killed"
        return .guestRequestFailed("\(failure): \(reason.isEmpty ? ending : reason)")
    }

    private static func collect(_ stream: GuestOutputStream, of channel: some GuestProcessChannel) async throws -> Data
    {
        var collected = Data()
        try await channel.receiveOutput(stream) { data in
            collected.append(data.prefix(64 * 1024 - collected.count))
        }
        return collected
    }
}
