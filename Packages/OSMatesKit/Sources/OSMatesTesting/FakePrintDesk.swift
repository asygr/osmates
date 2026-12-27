import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// The person at the print panel, scripted: each document takes the next answer, or waits for `answer`; a cancel takes
// the panel away.
public final class FakePrintDesk: PrintDesk, Sendable {
    private struct State {
        var answers: [PrintJobOutcome] = []
        var asked: [GuestPrintDocument] = []
        var contents: [Data] = []
        var hasWindow = true
        var waiting: CheckedContinuation<PrintJobOutcome, Never>?
    }

    private let state = Mutex(State())
    private let count = CountWatch()

    public init(_ answers: [PrintJobOutcome] = [], hasWindow: Bool = true) {
        state.withLock {
            $0.answers = answers
            $0.hasWindow = hasWindow
        }
    }

    public var asked: [GuestPrintDocument] { state.withLock { $0.asked } }
    // What each document's file held when the panel came.
    public var contents: [Data] { state.withLock { $0.contents } }
    public var isAsking: Bool { state.withLock { $0.waiting != nil } }

    // Returns once `count` documents were asked about: false when the test's time limit ended the wait.
    public func untilAsked(_ count: Int) async -> Bool {
        await self.count.until { $0 >= count }
    }

    public func answer(_ outcome: PrintJobOutcome) {
        state.withLock { state in
            defer { state.waiting = nil }
            return state.waiting
        }?.resume(returning: outcome)
    }

    public func ask(
        about document: GuestPrintDocument, waits: @escaping @Sendable () -> Void
    ) async -> PrintJobOutcome {
        let (scripted, hasWindow) = state.withLock { state in
            (state.answers.isEmpty ? nil : state.answers.removeFirst(), state.hasWindow)
        }
        if !hasWindow { waits() }
        let shown = { [self] in
            state.withLock { state in
                state.asked.append(document)
                state.contents.append((try? Data(contentsOf: document.file)) ?? Data())
                count.set(state.asked.count)
            }
        }
        if let scripted {
            shown()
            return scripted
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let isCancelled = state.withLock { state in
                    if Task.isCancelled { return true }
                    state.waiting = continuation
                    return false
                }
                if isCancelled { continuation.resume(returning: .cancelled) }
                shown()
            }
        } onCancel: {
            answer(.cancelled)
        }
    }
}
