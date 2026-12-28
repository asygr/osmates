import Foundation
import OSMatesDomain

// What `uiautomator dump` writes (frameworks/base, AccessibilityNodeInfoDumper): windows of display 0, each with its
// nodes, or with a plain dump the nodes of the active window alone.
struct UIDump: Sendable {
    static let maximumSize = 4 << 20
    static let maximumNodes = 10_000
    static let maximumDepth = 256
    static let maximumAttributes = 64

    struct Box: Equatable, Sendable {
        var left: Int
        var top: Int
        var right: Int
        var bottom: Int
    }

    struct Node: Sendable {
        var depth: Int
        var isWindow: Bool
        var attributes: [String: String]
        var box: Box?
        // What it is and where in its window, so another element in the same place isn't taken for it.
        var key: Int

        func text(_ name: String) -> String { attributes[name] ?? "" }
        func holds(_ name: String) -> Bool { attributes[name] == "true" }
        var isTextBox: Bool { text("class").hasSuffix("EditText") }
    }

    struct Failure: Error {
        let words: String
    }

    private(set) var nodes: [Node] = []
    // Which way display 0's screen was turned; nil when its windows disagree, as over a turn.
    let turn: ScreenTurn?

    init(_ xml: Data) throws(Failure) {
        guard xml.count <= Self.maximumSize else { throw Failure(words: "a screen of \(xml.count) bytes") }
        // A dump declares nothing, so there is no entity to expand, and it is UTF-8, which holds no NUL.
        guard xml.range(of: Data("<!".utf8)) == nil, !xml.contains(0) else {
            throw Failure(words: "a screen with a declaration")
        }
        let reader = Reader()
        let parser = XMLParser(data: xml)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), reader.failure == nil else {
            throw Failure(words: reader.failure ?? "a screen that isn't whole XML")
        }
        nodes = reader.nodes
        turn = reader.turns.count > 1 ? nil : reader.turns.first ?? ScreenTurn.none
    }

    // Preorder, so a subtree is the nodes after its root that are deeper.
    func subtree(of index: Int) -> Range<Int> {
        let end = nodes[(index + 1)...].firstIndex { $0.depth <= nodes[index].depth } ?? nodes.endIndex
        return index..<end
    }

    private final class Reader: NSObject, XMLParserDelegate {
        private struct Open {
            var key: Int
            var children = 0
            // How many windows of each title and kind came before, as a dump numbers and orders them anew.
            var windows: [[String?]: Int] = [:]
        }

        var nodes: [Node] = []
        var failure: String?
        private var open: [Open] = [Open(key: 0)]
        // Whether each open element is one of the nodes, and the display it says it is on.
        private var listed: [Bool] = []
        private var display = "0"
        // Quarters, as Android's Surface counts them.
        var turns: Set<ScreenTurn?> = []

        func parser(
            _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
            attributes: [String: String]
        ) {
            guard listed.count < UIDump.maximumDepth, nodes.count < UIDump.maximumNodes,
                attributes.count <= UIDump.maximumAttributes
            else { return stop(parser, "a screen of too many elements") }
            switch name {
            case "display": display = attributes["id"] ?? "0"
            case "hierarchy" where display == "0":
                turns.insert(Int(attributes["rotation"] ?? "0").flatMap { ScreenTurn(quarters: $0) })
            default: break
            }
            guard name == "node" || name == "window", display == "0" else { return listed.append(false) }
            var node = Node(
                depth: open.count - 1, isWindow: name == "window", attributes: attributes,
                box: UIDump.box(attributes["bounds"] ?? ""), key: 0)
            var hasher = Hasher()
            hasher.combine(open[open.count - 1].key)
            if node.isWindow {
                let kind = [attributes["type"], attributes["title"]]
                hasher.combine(kind)
                hasher.combine(open[open.count - 1].windows[kind, default: 0])
                open[open.count - 1].windows[kind, default: 0] += 1
            } else {
                hasher.combine(open[open.count - 1].children)
                for attribute in ["class", "package", "resource-id", "content-desc"] {
                    hasher.combine(attributes[attribute])
                }
                // A text box's text is what the person types.
                if !node.isTextBox { hasher.combine(attributes["text"]) }
            }
            node.key = hasher.finalize()
            open[open.count - 1].children += 1
            open.append(Open(key: node.key))
            nodes.append(node)
            listed.append(true)
        }

        func parser(
            _ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?
        ) {
            if listed.popLast() == true { open.removeLast() }
        }

        private func stop(_ parser: XMLParser, _ words: String) {
            failure = words
            parser.abortParsing()
        }
    }

    // [left,top][right,bottom], with nothing visible as an empty box.
    static func box(_ text: String) -> Box? {
        guard let match = text.wholeMatch(of: /\[(-?\d{1,6}),(-?\d{1,6})\]\[(-?\d{1,6}),(-?\d{1,6})\]/),
            let left = Int(match.1), let top = Int(match.2), let right = Int(match.3), let bottom = Int(match.4),
            left < right, top < bottom
        else { return nil }
        return Box(left: left, top: top, right: right, bottom: bottom)
    }
}

// The refs handed out for a dump's nodes, by which a later dump finds them again.
struct ElementRefs: Sendable {
    static let maximum = 50_000

    private var epoch: UInt64?
    private var tag = ""
    private var numbers: [Int: Int] = [:]
    private var keys: [String: Int] = [:]

    mutating func ref(for key: Int, epoch: UInt64) -> String {
        if self.epoch != epoch { restart(epoch) }
        if let number = numbers[key] { return "\(tag)\(number)" }
        let number = numbers.count + 1
        numbers[key] = number
        keys["\(tag)\(number)"] = key
        return "\(tag)\(number)"
    }

    // Every element of a listing has the same tag, so the refs start over between listings alone.
    mutating func makeRoom(for epoch: UInt64) {
        if numbers.count > Self.maximum { restart(epoch) }
    }

    func key(of ref: String, epoch: UInt64) -> Int? {
        self.epoch == epoch ? keys[ref] : nil
    }

    private mutating func restart(_ epoch: UInt64) {
        self.epoch = epoch
        numbers = [:]
        keys = [:]
        tag = String((0..<5).map { _ in "abcdefghijklmnopqrstuvwxyz".randomElement() ?? "a" })
    }
}
