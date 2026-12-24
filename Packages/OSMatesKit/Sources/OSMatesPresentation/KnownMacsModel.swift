import Foundation
import OSMatesApplication
import OSMatesDomain
import Observation

// The Macs this one is paired with as a device, for Settings > Remote (ADR-0279).
@MainActor
@Observable
public final class KnownMacsModel {
    public private(set) var macs: [KnownMac] = []
    // Of a removal.
    public var failure: (any Error)?
    @ObservationIgnored private let service: any KnownMacService

    public init(service: any KnownMacService) {
        self.service = service
    }

    // While the pane shows. The command line changes the list too.
    public func follow() async {
        var sequence: UInt64?
        while !Task.isCancelled {
            do {
                let list = try await service.knownMacs(after: sequence, waiting: .seconds(25))
                (macs, sequence) = (list.macs, list.sequence)
            } catch {
                guard (try? await Task.sleep(for: .seconds(5))) != nil else { return }
            }
        }
    }

    public func forget(_ mac: DeviceReference) async {
        do {
            _ = try await service.forgetKnownMac(mac.id.rawValue)
            macs.removeAll { $0.id == mac.id }
        } catch {
            failure = error
        }
    }
}
