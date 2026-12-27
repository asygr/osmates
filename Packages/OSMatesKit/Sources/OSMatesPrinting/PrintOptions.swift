import OSMatesApplication
import OSMatesDomain

// The job template attributes (RFC 8011 5.2) the print panel starts from; what else the guest asks for is named back to it.
struct PrintOptions: Hashable, Sendable {
    static let names: Set<String> = [
        "copies", "finishings", "media", "media-col", "orientation-requested", "output-bin", "print-color-mode",
        "print-quality", "printer-resolution", "sides",
    ]

    var copies = 1
    var sides = GuestPrintDocument.Sides.one
    var paper: GuestPrintDocument.Paper?
    var isGrey = false
    private(set) var unsupported: [IPPAttribute] = []

    init(_ attributes: [IPPAttribute]) {
        for attribute in attributes where !take(attribute) {
            unsupported.append(attribute)
        }
    }

    private mutating func take(_ attribute: IPPAttribute) -> Bool {
        guard attribute.values.count == 1, let value = attribute.values.first else { return false }
        switch attribute.name {
        case "copies":
            guard let count = value.number, (1...PrinterDescription.maximumCopies).contains(count) else { return false }
            copies = Int(count)
        case "sides":
            switch value.string {
            case "one-sided": sides = .one
            case "two-sided-long-edge": sides = .longEdge
            case "two-sided-short-edge": sides = .shortEdge
            default: return false
            }
        case "print-color-mode":
            guard let mode = value.string, PrinterDescription.colorModes.contains(mode) else { return false }
            isGrey = mode == "monochrome"
        case "orientation-requested":
            // The document's pages have it already.
            guard let orientation = value.number, orientation == 3 || orientation == 4 else { return false }
        case "media":
            guard let medium = PrinterDescription.media.first(where: { $0.name == value.string }) else { return false }
            paper = GuestPrintDocument.Paper(width: Int(medium.width), height: Int(medium.height))
        case "media-col":
            guard let size = Self.size(of: value) else { return false }
            paper = size
        case "print-quality", "finishings", "printer-resolution", "output-bin":
            return Self.defaults[attribute.name] == value
        default:
            return false
        }
        return true
    }

    private static let defaults: [String: IPPValue] = [
        "print-quality": .enumeration(4), "finishings": .enumeration(3), "printer-resolution": .resolution(600),
        "output-bin": .keyword("face-down"),
    ]

    // Up to the 2 m a roll could give; a size the Mac's printer lacks is the panel's to settle.
    private static func size(of value: IPPValue) -> GuestPrintDocument.Paper? {
        guard let members = value.members else { return nil }
        guard let size = members.first(where: { $0.name == "media-size" })?.values.first?.members else {
            let name = members.first { $0.name == "media-size-name" }?.values.first?.string
            return PrinterDescription.media.first { $0.name == name }.map {
                GuestPrintDocument.Paper(width: Int($0.width), height: Int($0.height))
            }
        }
        let sides = ["x-dimension", "y-dimension"].map { name in
            size.first { $0.name == name }?.values.first?.number
        }
        guard let width = sides[0], let height = sides[1], (1000...200_000).contains(width),
            (1000...200_000).contains(height)
        else { return nil }
        // Windows rounds a size down by a hundredth of a millimetre.
        let medium = PrinterDescription.media.first { abs($0.width - width) <= 50 && abs($0.height - height) <= 50 }
        return GuestPrintDocument.Paper(width: Int(medium?.width ?? width), height: Int(medium?.height ?? height))
    }
}
