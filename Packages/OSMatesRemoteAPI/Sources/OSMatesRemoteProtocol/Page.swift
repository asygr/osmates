// A part of a list, whose cursor is the last one's ID.
public struct Page<Item> {
    public static var longest: Int { 200 }

    public var items: [Item]
    public var next: String?

    public init(_ items: [Item], limit: Int?, cursor: String?, id: (Item) -> String) throws {
        let limit = try Self.length(limit)
        var start = 0
        if let cursor {
            guard let last = items.firstIndex(where: { id($0) == cursor }) else { throw Self.expired }
            start = last + 1
        }
        let page = items.dropFirst(start).prefix(limit)
        self.items = Array(page)
        next = start + page.count < items.count ? page.last.map(id) : nil
    }

    public static func length(_ limit: Int?) throws -> Int {
        let limit = limit ?? 100
        guard (1...longest).contains(limit) else {
            throw ProblemError(400, .invalidRequest, "A page has 1 to \(longest) items.")
        }
        return limit
    }

    public static var expired: ProblemError {
        ProblemError(400, .invalidRequest, "The list has changed. Start it again.")
    }
}
