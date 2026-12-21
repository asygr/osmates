import Foundation

// S3's XML bodies through Foundation's XMLParser, which leaves external entities unresolved: an error's `<Error>`, from
// S3's "Error responses", and a ListObjectsV2 page's `<ListBucketResult>`.
enum S3XML {
    struct ErrorBody: Hashable, Sendable {
        var code: String
        var message: String
    }

    // Nil for a body that is not an error, as a HEAD's empty one.
    static func error(in data: Data) -> ErrorBody? {
        guard let document = XMLFields(data, records: []), document.root == "Error" else { return nil }
        return ErrorBody(
            code: (document.fields["Code"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            message: String((document.fields["Message"] ?? "").prefix(512)))
    }

    // Every key starts with the bytes of `prefix`, and a truncated page names the next: a page that breaks either is
    // refused, so a listing never reaches past the prefix it asked for.
    static func listPage(_ data: Data, prefix: String) throws -> S3ListPage {
        guard let document = XMLFields(data, records: ["Contents", "CommonPrefixes"]),
            document.root == "ListBucketResult"
        else {
            throw S3Error.unexpectedAnswer(status: 200, reason: "its list is not a ListBucketResult")
        }
        let isEncoded = document.fields["EncodingType"] == "url"
        func name(_ text: String?) -> String? {
            guard let name = isEncoded ? text.map(decoded) : text, name.utf8.starts(with: prefix.utf8) else {
                return nil
            }
            return name
        }
        let objects = try document.records.filter { $0.name == "Contents" }.map(\.fields).map { fields in
            guard let key = name(fields["Key"]), let etag = fields["ETag"],
                let size = fields["Size"].flatMap({ UInt64($0.trimmingCharacters(in: .whitespacesAndNewlines)) }),
                let modified = fields["LastModified"].flatMap(date)
            else {
                throw S3Error.unexpectedAnswer(status: 200, reason: "its list holds an object it doesn't describe")
            }
            return S3ListedObject(key: key, etag: etag, size: size, lastModified: modified)
        }
        let prefixes = try document.records.filter { $0.name == "CommonPrefixes" }.map { record in
            guard let found = name(record.fields["Prefix"]), found.utf8.count > prefix.utf8.count else {
                throw S3Error.unexpectedAnswer(status: 200, reason: "its list holds a prefix outside the one asked")
            }
            return found
        }
        let truncated = document.fields["IsTruncated"]?.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
        let next = document.fields["NextContinuationToken"].flatMap { $0.isEmpty ? nil : $0 }
        guard !truncated || next != nil else {
            throw S3Error.unexpectedAnswer(status: 200, reason: "its list is cut short with no continuation token")
        }
        return S3ListPage(objects: objects, prefixes: prefixes, next: truncated ? next : nil)
    }

    // `encoding-type=url`: percent-encoded, a space as `+`. Bytes that are no UTF-8 name nothing of a store's, and
    // don't fail the page.
    private static func decoded(_ text: String) -> String {
        var bytes: [UInt8] = []
        var rest = text.utf8[...]
        while let byte = rest.popFirst() {
            if byte == UInt8(ascii: "%"), let value = UInt8(String(decoding: rest.prefix(2), as: UTF8.self), radix: 16)
            {
                bytes.append(value)
                rest = rest.dropFirst(2)
            } else {
                bytes.append(byte == UInt8(ascii: "+") ? UInt8(ascii: " ") : byte)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    // `2009-10-12T17:50:30.000Z`, with or without the fraction.
    private static func date(_ text: String) -> Date? {
        try? Date(
            text.trimmingCharacters(in: .whitespacesAndNewlines),
            strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

// The root's name, the text of each element under the root, and that of each element under every element under the
// root named in `records`, in order; deeper elements are left out.
private final class XMLFields: NSObject, XMLParserDelegate {
    private(set) var root = ""
    private(set) var fields: [String: String] = [:]
    private(set) var records: [(name: String, fields: [String: String])] = []
    private let recordNames: Set<String>
    private var depth = 0
    private var text = ""
    private var current: [String: String]?

    init?(_ data: Data, records: Set<String>) {
        recordNames = records
        super.init()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        guard parser.parse() else { return nil }
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String] = [:]
    ) {
        depth += 1
        if depth == 1 {
            root = elementName
        } else if depth == 2, recordNames.contains(elementName) {
            current = [:]
        }
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        text += String(decoding: block, as: UTF8.self)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        if depth == 2, recordNames.contains(elementName), let current {
            records.append((elementName, current))
            self.current = nil
        } else if depth == 2 {
            fields[elementName] = text
        } else if depth == 3, current != nil {
            current?[elementName] = text
        }
        depth -= 1
        text = ""
    }
}
