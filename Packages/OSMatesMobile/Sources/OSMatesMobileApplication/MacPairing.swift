import Foundation
import OSMatesMobileDomain

// Pairs with one Mac. The person at the Mac allows it, and after a typed address the person here says that both show
// the same digits: whatever sits in between could answer "allowed" by itself.
public actor MacPairing {
    private let service: any PairingService
    private let library: MacLibrary
    private let device: DeviceDescription
    private var conversation: (any PairingConversation)?
    private var isMatched = false
    private var isAgain = false
    private var isCancelled = false
    private var waiter: CheckedContinuation<Void, Never>?

    public init(service: any PairingService, library: MacLibrary, device: DeviceDescription) {
        self.service = service
        self.library = library
        self.device = device
    }

    // The six digits, once the Mac asks.
    public func ask(_ target: PairingTarget) async throws(PairingFailure) -> String {
        switch target {
        case .code: isMatched = true
        // It knows the Mac's key, and the Mac this device's.
        case .again: (isMatched, isAgain) = (true, true)
        case .address: break
        }
        // Keys that are gone while a Mac still knows them aren't made anew behind the person's back.
        let isFirst = await library.macs.isEmpty
        let conversation = try await service.ask(target, as: device, isFirst: isFirst)
        guard !isCancelled else {
            await conversation.cancel()
            conversation.close()
            throw .otherDigits
        }
        self.conversation = conversation
        return conversation.digits
    }

    public func digitsMatch() {
        isMatched = true
        waiter?.resume()
        waiter = nil
    }

    // Returns once both sides said yes and the Mac is in the library.
    public func added() async throws(PairingFailure) -> PairedMac {
        guard let conversation else { throw .expired }
        defer { conversation.close() }
        let mac = try await conversation.allowed()
        if !isMatched, !isCancelled { await withCheckedContinuation { waiter = $0 } }
        guard !isCancelled else { throw .otherDigits }
        if isAgain {
            // Connects with the new key.
            await library.retry(mac.id)
        } else {
            do { try await library.add(mac) } catch { throw .notSaved }
        }
        return mac
    }

    public func cancel() async {
        isCancelled = true
        waiter?.resume()
        waiter = nil
        await conversation?.cancel()
        conversation?.close()
    }
}
