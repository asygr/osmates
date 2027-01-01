import Foundation
import OSMatesDomain

// A .pvm folder's config.pvs, by the schema and constants its maker published (ADR-0117 point 3): the machine's name,
// its resources, its first network card's address and its disks. It only ever adds to what the disks say, so a file
// that does not read is nil, and a value out of its bounds counts as absent.
struct PVSFile: Equatable {
    struct Disk: Equatable {
        // A path, relative to the machine's folder when the disk is in it.
        var file: String
        var controller: ImportController?
    }

    static let fileName = "config.pvs"
    static let mostDevices = 64
    // PDE_HARD_DISK.
    private static let hardDisk = 6

    // Nil when it is no name for a machine here.
    var name: String?
    var cpuCount: Int?
    // Bytes, from RAM's MiB.
    var memorySize: UInt64?
    // The first enabled card's; a multicast address is none.
    var macAddress: MACAddress?
    // The enabled ones, those of the boot order first.
    var disks: [Disk]

    init?(_ data: Data) {
        let reader = Reader(skipsLongText: true)
        guard reader.read(data) else { return nil }
        name = reader.name.flatMap { MachineName.problem(of: MachineName.normalized($0)) == nil ? $0 : nil }
        cpuCount = reader.cpuCount.flatMap { (1...1024).contains($0) ? $0 : nil }
        memorySize = reader.memory.flatMap { (1...(64 << 20)).contains($0) ? UInt64($0) << 20 : nil }
        macAddress = reader.cards.first(where: \.isEnabled)?.address.flatMap(Self.address)
        let bootOrder = reader.bootDevices.filter { $0.isInUse && $0.type == Self.hardDisk }
            .sorted { ($0.number ?? .max) < ($1.number ?? .max) }.compactMap(\.index)
        let enabled = reader.disks.filter { $0.isEnabled && $0.file != nil }
        let booting = bootOrder.compactMap { index in enabled.firstIndex { $0.index == index } }
        let rest = enabled.indices.filter { !booting.contains($0) }
        var placed: Set<Int> = []
        disks = (booting + rest).filter { placed.insert($0).inserted }.compactMap { position in
            let disk = enabled[position]
            return disk.file.map { Disk(file: $0, controller: disk.interface.flatMap(Self.controller)) }
        }
    }

    // PRL_MASS_STORAGE_INTERFACE_TYPE as Parallels Desktop's SDK gives it; 3 is virtio in its maker's server product.
    private static func controller(_ type: Int) -> ImportController? {
        switch type {
        case 0: .ide
        case 1: .scsi
        case 2: .sata
        case 3: .nvme
        default: nil
        }
    }

    // Twelve hex digits without separators.
    private static func address(_ text: String) -> MACAddress? {
        guard text.isASCIIHex(count: 12, allowingUppercase: true) else { return nil }
        let digits = Array(text)
        let pairs = stride(from: 0, to: 12, by: 2).map { String(digits[$0...$0 + 1]) }
        return MACAddress(pairs.joined(separator: ":")).flatMap { $0.isMulticast ? nil : $0 }
    }

    private final class Reader: BoundedXMLReader {
        struct PartialDisk {
            var index: Int?
            var isEnabled = true
            var file: String?
            var interface: Int?
        }

        struct Card {
            var isEnabled = true
            var address: String?
        }

        struct BootDevice {
            var index: Int?
            var type: Int?
            var number: Int?
            var isInUse = false
        }

        var name: String?
        var cpuCount: Int?
        var memory: Int?
        var disks: [PartialDisk] = []
        var cards: [Card] = []
        var bootDevices: [BootDevice] = []

        override func began(_ inside: [String]) -> Bool {
            switch inside {
            case ["Hardware", "Hdd"]: disks.append(PartialDisk())
            case ["Hardware", "NetworkAdapter"]: cards.append(Card())
            case ["Settings", "Startup", "BootingOrder", "BootDevice"]: bootDevices.append(BootDevice())
            default: break
            }
            return [disks.count, cards.count, bootDevices.count].allSatisfy { $0 <= PVSFile.mostDevices }
        }

        override func ended(_ inside: [String], _ value: String) {
            let text = value.isEmpty ? nil : value
            let number = value.isASCIIDigits() ? Int(value) : nil
            switch inside {
            case ["Identification", "VmName"]: name = text
            case ["Hardware", "Cpu", "Number"]: cpuCount = number
            case ["Hardware", "Memory", "RAM"]: memory = number
            case ["Hardware", "Hdd", "Index"]: disks[disks.count - 1].index = number
            case ["Hardware", "Hdd", "Enabled"]: disks[disks.count - 1].isEnabled = number != 0
            case ["Hardware", "Hdd", "SystemName"]: disks[disks.count - 1].file = text
            case ["Hardware", "Hdd", "InterfaceType"]: disks[disks.count - 1].interface = number
            case ["Hardware", "NetworkAdapter", "Enabled"]: cards[cards.count - 1].isEnabled = number != 0
            case ["Hardware", "NetworkAdapter", "MAC"]: cards[cards.count - 1].address = text
            case ["Settings", "Startup", "BootingOrder", "BootDevice", "Index"]:
                bootDevices[bootDevices.count - 1].index = number
            case ["Settings", "Startup", "BootingOrder", "BootDevice", "Type"]:
                bootDevices[bootDevices.count - 1].type = number
            case ["Settings", "Startup", "BootingOrder", "BootDevice", "BootingNumber"]:
                bootDevices[bootDevices.count - 1].number = number
            case ["Settings", "Startup", "BootingOrder", "BootDevice", "InUse"]:
                bootDevices[bootDevices.count - 1].isInUse = number == 1
            default: break
            }
        }
    }
}
