import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import Observation

// The last picture of each machine's screen, in memory.
@Observable
public final class PictureModel {
    private var pictures: [MachineReference: MachinePicture] = [:]
    private let library: MacLibrary

    init(library: MacLibrary) {
        self.library = library
    }

    public func png(of reference: MachineReference) -> Data? { pictures[reference]?.png }

    public func load(_ reference: MachineReference) async {
        let tag = pictures[reference]?.tag
        do throws(MacFailure) {
            let picture = try await library.read(reference.macID) { link throws(MacFailure) in
                try await link.picture(of: reference.machineID, unlessTagged: tag)
            }
            if let picture { pictures[reference] = picture }
        } catch {
            // The Mac has none. Any other failure leaves the last one.
            if case .refused = error { pictures[reference] = nil }
        }
    }

    // Nothing stays of a Mac that was removed or of a machine that is gone.
    func keep(of macs: [MacSnapshot]) {
        pictures = pictures.filter { reference, _ in
            guard let mac = macs.first(where: { $0.id == reference.macID }) else { return false }
            return mac.machines?.contains { $0.id == reference.machineID } != false
        }
    }
}
