import Foundation

// XMLParser over another app's XML, an untrusted file, within the bounds of ADR-0117: UTF-8 only, no document type or
// declaration, and limits on size, nesting, elements and each element's text. A subclass keeps what it needs.
class BoundedXMLReader: NSObject, XMLParserDelegate {
    static let largestFile = 1 << 20
    static let deepestNesting = 16
    static let mostElements = 10_000
    static let longestText = 4096

    private let skipsLongText: Bool
    private var path: [String] = []
    private var elements = 0
    private var text = ""
    private var textIsTooLong = false
    private var refused = false

    // Longer text refuses the file, or with `skipsLongText` counts as empty.
    init(skipsLongText: Bool = false) {
        self.skipsLongText = skipsLongText
    }

    // `inside` is the element's path below the root. False refuses the file.
    func began(_ inside: [String]) -> Bool { true }

    func ended(_ inside: [String], _ value: String) {}

    final func read(_ data: Data) -> Bool {
        // A document type could declare entities; none is taken, and the check sees it only in UTF-8.
        guard data.count <= Self.largestFile, Self.isUTF8(data), data.range(of: Data("<!DOCTYPE".utf8)) == nil else {
            return false
        }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = self
        return parser.parse() && !refused
    }

    // XML holds no NUL, so one means UTF-16 or UTF-32, as a byte order mark does; a declaration names UTF-8 or none.
    static func isUTF8(_ data: Data) -> Bool {
        let body = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data[...]
        guard body.first == UInt8(ascii: "<"), !body.contains(0) else { return false }
        guard body.starts(with: Data("<?xml".utf8)), let end = body.range(of: Data("?>".utf8)) else { return true }
        let declaration = String(decoding: body[..<end.lowerBound], as: UTF8.self)
        guard declaration.contains("encoding") else { return true }
        guard let named = declaration.firstMatch(of: /encoding\s*=\s*["']([A-Za-z0-9._-]+)["']/) else { return false }
        return ["utf-8", "utf8", "us-ascii"].contains(named.1.lowercased())
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String] = [:]
    ) {
        guard !refused else { return }
        elements += 1
        guard elements <= Self.mostElements, path.count < Self.deepestNesting else {
            refuse(parser)
            return
        }
        path.append(elementName)
        startText()
        if !began(Array(path.dropFirst())) { refuse(parser) }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard !textIsTooLong else { return }
        guard text.utf8.count + string.utf8.count <= Self.longestText else {
            guard skipsLongText else {
                refuse(parser)
                return
            }
            text = ""
            textIsTooLong = true
            return
        }
        text += string
    }

    func parser(
        _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?
    ) {
        guard !refused else { return }
        ended(Array(path.dropFirst()), text.trimmingCharacters(in: .whitespacesAndNewlines))
        path.removeLast()
        startText()
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        refuse(parser)
    }

    func parser(
        _ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?,
        systemID: String?
    ) {
        refuse(parser)
    }

    func parser(
        _ parser: XMLParser, foundUnparsedEntityDeclarationWithName name: String, publicID: String?,
        systemID: String?, notationName: String?
    ) {
        refuse(parser)
    }

    func parser(_ parser: XMLParser, foundElementDeclarationWithName elementName: String, model: String) {
        refuse(parser)
    }

    func parser(
        _ parser: XMLParser, foundAttributeDeclarationWithName attributeName: String,
        forElement elementName: String,
        type: String?, defaultValue: String?
    ) {
        refuse(parser)
    }

    func parser(
        _ parser: XMLParser, foundNotationDeclarationWithName name: String, publicID: String?, systemID: String?
    ) {
        refuse(parser)
    }

    private func startText() {
        text = ""
        textIsTooLong = false
    }

    private func refuse(_ parser: XMLParser) {
        refused = true
        parser.abortParsing()
    }
}
