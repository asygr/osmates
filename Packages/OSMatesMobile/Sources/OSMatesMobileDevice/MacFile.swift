import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain

public actor MacFile: MacStore {
    private let file: KeptFile<[PairedMac]>

    public init(folder: URL) { file = KeptFile(url: folder.appending(path: "Macs.json")) }

    public func load() throws -> [PairedMac] { try file.load() ?? [] }
    public func save(_ macs: [PairedMac]) throws { try file.save(macs) }
}
