import Foundation
import OSMatesApplication
import OSMatesDomain
import Observation

// The iPhones and iPads of the remote API: the list, the sheet that adds one, and the question of one that asks. One
// long read of osmatesd's at a time for the app's life; a question is announced unless the sheet shows it.
@MainActor
@Observable
public final class PairedDevicesModel {
    public typealias Question = PairedDevicesStatus.Question

    public struct Timing: Sendable {
        public var wait: Duration
        public var retry: Duration

        public init(wait: Duration = .seconds(25), retry: Duration = .seconds(5)) {
            self.wait = wait
            self.retry = retry
        }
    }

    public struct Alerts {
        public var announce: @MainActor (Question) -> Void
        public var withdraw: @MainActor (UUID) -> Void

        public init(
            announce: @escaping @MainActor (Question) -> Void = { _ in },
            withdraw: @escaping @MainActor (UUID) -> Void = { _ in }
        ) {
            self.announce = announce
            self.withdraw = withdraw
        }
    }

    // An answer that didn't reach osmatesd, which its question's own view shows.
    public struct AnswerFailure: Sendable {
        public var question: UUID
        public var error: any Error
    }

    // What the sheet shows.
    public enum Adding: Sendable {
        case opening
        case window(PairedDevicesStatus.Window)
        case question(Question)
        case added(String)
        // Nothing was allowed, and the window is gone.
        case over
        case failed(any Error)
    }

    public private(set) var devices: [PairedDevice] = []
    // The Mac serves the remote API.
    public private(set) var isServed = false
    public private(set) var question: Question?
    public private(set) var adding: Adding?
    public private(set) var answerFailure: AnswerFailure?
    // Of a removal, or of a change to what a Mac may send.
    public var failure: (any Error)?
    @ObservationIgnored private let service: any PairedDeviceService
    @ObservationIgnored private let alerts: Alerts
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private var sequence: UInt64?
    @ObservationIgnored private var announced: UUID?
    // Whose answer is on its way: a read that finds the question gone doesn't know what the answer was.
    @ObservationIgnored private var answering: UUID?
    @ObservationIgnored private var answered: UUID?
    // The sheet asked for a window, which osmatesd may still have.
    @ObservationIgnored private var hasWindow = false
    @ObservationIgnored private var following: Task<Void, Never>?

    public init(service: any PairedDeviceService, alerts: Alerts = Alerts(), timing: Timing = Timing()) {
        self.service = service
        self.alerts = alerts
        self.timing = timing
    }

    @discardableResult
    public func follow() -> Task<Void, Never> {
        if let following { return following }
        let task = Task { [weak self] in
            while !Task.isCancelled, let self {
                do {
                    let status = try await service.pairedDevicesStatus(after: sequence, waiting: timing.wait)
                    // It began before this model's own change. The next one reads what is now.
                    if let sequence, status.sequence < sequence { self.sequence = nil } else { show(status) }
                } catch is CancellationError {
                    return
                } catch {
                    show(PairedDevicesStatus(sequence: 0, isServed: false))
                    sequence = nil
                    try? await Task.sleep(for: timing.retry)
                }
            }
        }
        following = task
        return task
    }

    private func show(_ read: PairedDevicesStatus) {
        var status = read
        // It was read before the answer and came after it.
        if status.question?.id == answered { status.question = nil }
        sequence = status.sequence
        devices = status.devices
        isServed = status.isServed
        question = status.question
        switch adding {
        case .question(let asked)? where asked.id == answering: break
        case .question(let asked)? where status.question == nil && status.window == nil:
            adding = problem(with: asked).map(Adding.failed) ?? .over
        case .window?, .question?: adding = Self.adding(status)
        case .opening?, .added?, .over?, .failed?, nil: break
        }
        announceQuestion()
    }

    private static func adding(_ status: PairedDevicesStatus) -> Adding {
        status.question.map(Adding.question) ?? status.window.map(Adding.window) ?? .over
    }

    private func announceQuestion() {
        let shown = adding == nil ? question : nil
        guard shown?.id != announced else { return }
        if let announced { alerts.withdraw(announced) }
        announced = shown?.id
        if let shown { alerts.announce(shown) }
    }

    // MARK: - Its link

    nonisolated static let host = "device"

    // What the app's notification opens: the question's ID and nothing else, so it can't answer anything.
    nonisolated public static func link(to question: UUID) -> URL {
        URL(string: "\(CloudConsentID.scheme)://\(host)/\(question.uuidString)") ?? URL(filePath: "/")
    }

    // Nil for another link.
    nonisolated public static func question(in url: URL) -> UUID? {
        guard url.scheme == CloudConsentID.scheme, url.host() == host, url.pathComponents.count == 2,
            let id = UUID(uuidString: url.lastPathComponent), url == link(to: id)
        else { return nil }
        return id
    }

    // MARK: - The sheet

    public func add(by method: DevicePairingMethod) async {
        adding = .opening
        hasWindow = true
        answerFailure = nil
        announceQuestion()
        do {
            let status = try await service.openDeviceWindow(method)
            // The sheet closed meanwhile.
            guard adding != nil else {
                try? await service.closeDeviceWindow()
                return
            }
            adding = Self.adding(status)
            show(status)
        } catch {
            guard adding != nil, !Task.isCancelled else { return }
            adding = .failed(error)
        }
    }

    public func endAdding() async {
        adding = nil
        answerFailure = nil
        guard hasWindow else { return }
        hasWindow = false
        // The device that asked learns that nobody answers. A paired one still asks, now without the sheet.
        question = nil
        try? await service.closeDeviceWindow()
    }

    // MARK: - Answers

    public func answer(_ asked: Question, allow: Bool) async {
        answering = asked.id
        answerFailure = nil
        do {
            let answer = try await service.answerDevicePairing(asked.id, allow: allow)
            answering = nil
            answered = asked.id
            if question?.id == asked.id { question = nil }
            if case .question(let shown)? = adding, shown.id == asked.id {
                // A paired device's new keys took the place of the sheet's code, which goes on.
                guard answer.method != .again else { return await refresh() }
                adding = allow ? .added(asked.name) : .over
                // The device that was allowed used it up.
                if allow { hasWindow = false }
            }
            announceQuestion()
        } catch {
            answering = nil
            answerFailure = AnswerFailure(question: asked.id, error: error)
            await refresh()
        }
    }

    // Why the last answer to it didn't count.
    public func problem(with asked: Question) -> (any Error)? {
        answerFailure.flatMap { $0.question == asked.id ? $0.error : nil }
    }

    private func refresh() async {
        if let status = try? await service.pairedDevicesStatus(after: nil, waiting: .zero) { show(status) }
    }

    // The window that showed it closed.
    public func forgetAnswerFailure() { answerFailure = nil }

    // `mac` is what that Mac is called in the stores both use. Nil lets it send nothing.
    public func allowArrivals(from device: PairedDevice, as mac: String?) async {
        do {
            try await service.allowArrivals(from: device.id, as: mac)
            if let index = devices.firstIndex(where: { $0.id == device.id }) { devices[index].sendsAs = mac }
        } catch {
            failure = error
        }
    }

    public func remove(_ device: PairedDevice) async {
        do {
            _ = try await service.removePairedDevice(device.id)
            devices.removeAll { $0.id == device.id || $0.owner == device.id }
        } catch {
            failure = error
        }
    }
}
