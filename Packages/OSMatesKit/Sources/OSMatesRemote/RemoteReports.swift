import Foundation
import OSMatesApplication
import OSMatesDomain
import os

// What the listener tells osmatesd in the order it happened, without holding a connection up: that it serves, each
// device's connections, and once in a while how many unknown keys' requests it refused.
final class RemoteReports: Sendable {
    private static let logger = Logger(subsystem: "com.osmates.OSMates", category: "remote")

    private let calls: AsyncStream<DeviceCall>.Continuation
    private let sending: Task<Void, Never>
    private let counting: Task<Void, Never>
    private let strangers = Shared(0)

    init(to service: any DeviceCallService, every pause: Duration = .seconds(60)) {
        let (stream, calls) = AsyncStream.makeStream(of: DeviceCall.self)
        self.calls = calls
        sending = Task {
            for await call in stream {
                do {
                    _ = try await service.answer(call)
                } catch {
                    // The next state asks for what is missing.
                    Self.logger.error("osmatesd took no report: \(String(describing: error), privacy: .private)")
                }
            }
        }
        counting = Task { [strangers] in
            while (try? await Task.sleep(for: pause)) != nil {
                Self.flush(strangers, into: calls)
            }
        }
    }

    func send(_ call: DeviceCall) { calls.yield(call) }

    func refusedStranger() { strangers.withLock { $0 += 1 } }

    private static func flush(_ strangers: Shared<Int>, into calls: AsyncStream<DeviceCall>.Continuation) {
        let count = strangers.withLock { count in
            defer { count = 0 }
            return count
        }
        if count > 0 { calls.yield(.refusedStrangers(count)) }
    }

    // Returns once osmatesd has everything.
    func finish() async {
        counting.cancel()
        Self.flush(strangers, into: calls)
        calls.finish()
        await sending.value
    }
}
