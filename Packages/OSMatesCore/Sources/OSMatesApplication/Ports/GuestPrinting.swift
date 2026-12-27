import Foundation
import OSMatesDomain

// What the guest printed: a PDF in a private file of the worker, and how the guest wants it on paper (ADR-0293).
public struct GuestPrintDocument: Hashable, Sendable {
    public enum Sides: Hashable, Sendable {
        case one
        case longEdge
        case shortEdge
    }

    // In hundredths of a millimetre.
    public struct Paper: Hashable, Sendable {
        public var width: Int
        public var height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    // Text of the guest without control characters.
    public var name: String
    public var file: URL
    public var copies: Int
    public var sides: Sides
    public var paper: Paper?
    public var isGrey: Bool

    public init(
        name: String, file: URL, copies: Int = 1, sides: Sides = .one, paper: Paper? = nil, isGrey: Bool = false
    ) {
        self.name = name
        self.file = file
        self.copies = copies
        self.sides = sides
        self.paper = paper
        self.isGrey = isGrey
    }
}

// The Mac's print panel, which only the person answers. Cancelling the task takes it away.
public protocol PrintDesk: Sendable {
    // Returns once the person answered. `waits` is called when there is no window to ask on, before it waits for one.
    func ask(
        about document: GuestPrintDocument, waits: @escaping @Sendable () -> Void
    ) async -> PrintJobOutcome
}

public enum GuestPrintReport: Hashable, Sendable {
    // The document's name: it waits for a window to ask on.
    case waits(String)
    case ended(String, PrintJobOutcome)
    // The last one.
    case stopped
}

public typealias GuestPrintingFactory =
    @Sendable (_ report: @escaping @Sendable (GuestPrintReport) -> Void) -> any GuestPrinting

// The printer the guest prints to: it speaks IPP over connections the guest agent took in the guest.
public protocol GuestPrinting: Sendable {
    // Serves one connection to its end.
    func serve(_ connection: any HostStream) async
    // Ends every job and removes its document.
    func stop() async
}
