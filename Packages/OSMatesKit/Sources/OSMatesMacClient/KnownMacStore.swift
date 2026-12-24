import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesMobileApplication
import OSMatesMobileDomain

// osmatesd keeps the Macs, because it says which of them osmates-remoted connects to.
public actor KeptMacs: MacStore {
    private let macs: any KnownMacService
    private var last: [OSMatesMobileDomain.PairedMac] = []

    public init(_ macs: any KnownMacService) {
        self.macs = macs
    }

    public func load() async throws -> [OSMatesMobileDomain.PairedMac] {
        last = try await macs.knownMacs(after: nil, waiting: .zero).macs.map(OSMatesMobileDomain.PairedMac.init)
        return last
    }

    public func save(_ list: [OSMatesMobileDomain.PairedMac]) async throws {
        for mac in list where last.first(where: { $0.id == mac.id }) != mac {
            guard let known = KnownMac(mac) else { throw CocoaError(.fileWriteUnknown) }
            let old = last.first { $0.id == mac.id }
            // Only the person's pairing brings keys. A connection tells of the rest.
            if old?.pin == mac.pin, old?.deviceID == mac.deviceID, old?.signingKey == mac.signingKey {
                try await macs.updateKnownMac(known)
            } else {
                try await macs.addKnownMac(known)
            }
        }
        let gone = last.filter { mac in !list.contains { $0.id == mac.id } }
        if !gone.isEmpty {
            // The command line may have been first.
            let kept = try await macs.knownMacs(after: nil, waiting: .zero).macs
            for mac in gone where kept.contains(where: { $0.id.rawValue == mac.id }) {
                _ = try await macs.forgetKnownMac(mac.id)
            }
        }
        last = list
    }
}
