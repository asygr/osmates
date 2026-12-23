import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import Observation

@Observable
public final class AddMacModel: Identifiable {
    public enum Entry: Hashable, Sendable { case code, address }

    public struct Comparison: Hashable, Sendable {
        public var digits: String
        // Known from the code.
        public var macName: String?
        // The person says here too that both show the same.
        public var asksHere: Bool

        public init(digits: String, macName: String?, asksHere: Bool) {
            self.digits = digits
            self.macName = macName
            self.asksHere = asksHere
        }
    }

    public enum Step: Hashable, Sendable {
        case start
        case asking(macName: String?)
        case comparing(Comparison)
        case failed(PairingFailure, macName: String?)
        case added(PairedMac)
    }

    public private(set) var step = Step.start
    // What the person opened from the start: the scanner or the address.
    public var entries: [Entry] = []
    public var address = ""
    // The scanner saw a code that isn't a Mac's.
    public private(set) var scanFailure: PairingFailure?

    private let service: any PairingService
    private let makePairing: () -> MacPairing
    private var pairing: MacPairing?
    private var target: PairingTarget?
    private var run: Task<Void, Never>?

    public init(service: any PairingService, makePairing: @escaping () -> MacPairing) {
        self.service = service
        self.makePairing = makePairing
    }

    // MARK: - What the person does

    public func scanned(_ text: String) {
        guard step == .start else { return }
        do throws(PairingFailure) {
            pair(with: .code(try service.code(in: text)))
        } catch {
            scanFailure = error
        }
    }

    public var canConnect: Bool { !address.trimmingCharacters(in: .whitespaces).isEmpty }

    public func connect() {
        guard canConnect else { return }
        guard let address = MacAddress(address) else {
            step = .failed(.notAnAddress, macName: nil)
            return
        }
        pair(with: .address(address))
    }

    public func sameDigits() {
        guard case .comparing(var comparison) = step, comparison.asksHere else { return }
        comparison.asksHere = false
        step = .comparing(comparison)
        Task { [pairing] in await pairing?.digitsMatch() }
    }

    public func otherDigits() {
        guard case .comparing(let comparison) = step else { return }
        end()
        step = .failed(.otherDigits, macName: comparison.macName)
    }

    // The same code or address may do next time.
    public var canRepeat: Bool {
        guard case .failed(let failure, _) = step, let target else { return false }
        return failure.isPassing(for: target)
    }

    // The next try starts at the scanner.
    public var needsNewCode: Bool { !canRepeat && entries == [.code] }

    // On with the same Mac where that can help, or back to where the person was.
    public func tryAgain() {
        guard case .failed = step else { return }
        if let target, canRepeat { pair(with: target) } else { startOver(at: entries) }
    }

    public func startOver(at entries: [Entry]) {
        end()
        scanFailure = nil
        target = nil
        step = .start
        self.entries = entries
    }

    // The system's question about the local network is answered, or the person was in Settings.
    public func cameBack() {
        if case .failed(.mac(.localNetworkDenied), _) = step { tryAgain() }
    }

    public func cancel() { end() }

    // MARK: -

    private func end() {
        run?.cancel()
        run = nil
        guard let old = pairing else { return }
        pairing = nil
        Task { await old.cancel() }
    }

    private func pair(with target: PairingTarget) {
        end()
        self.target = target
        scanFailure = nil
        let (name, asksHere) =
            switch target {
            case .code(let code): (String?.some(code.name), false)
            case .address: (nil, true)
            case .again(let mac): (mac.name, false)
            }
        step = .asking(macName: name)
        let pairing = makePairing()
        self.pairing = pairing
        run = Task { [weak self] in
            let next: Step
            do throws(PairingFailure) {
                let digits = try await pairing.ask(target)
                guard !Task.isCancelled else { return }
                self?.step = .comparing(Comparison(digits: digits, macName: name, asksHere: asksHere))
                next = .added(try await pairing.added())
            } catch {
                next = .failed(error, macName: name)
            }
            guard !Task.isCancelled else { return }
            self?.pairing = nil
            self?.step = next
        }
    }
}

extension PairingFailure {
    fileprivate func isPassing(for target: PairingTarget) -> Bool {
        // A code holds one window's secret and one Mac's key. An address stays right.
        let isCode = if case .code = target { true } else { false }
        return switch self {
        case .busy, .notSaved: true
        case .closed: !isCode
        case .mac(.otherComputer): !isCode
        case .mac(let failure): failure != .appTooOld
        case .notAPairingCode, .notAnAddress, .codeOutOfDate, .refused, .expired, .otherDigits: false
        }
    }
}
