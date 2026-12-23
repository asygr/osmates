import Foundation
import OSMatesDomain

// A reader whose language is not English.
public enum ReaderWording {
    // A bundle whose one language is Vietnamese, as the app's catalog compiles to.
    public static func vietnamese(_ strings: [String: String]) throws -> Wording {
        let root = FileManager.default.temporaryDirectory.appending(path: "wording-\(UUID().uuidString).bundle")
        let language = root.appending(path: "vi.lproj")
        try FileManager.default.createDirectory(at: language, withIntermediateDirectories: true)
        try PropertyListEncoder().encode(strings).write(to: language.appending(path: "Localizable.strings"))
        try PropertyListEncoder().encode(["CFBundleDevelopmentRegion": "vi", "CFBundleIdentifier": "test.wording"])
            .write(to: root.appending(path: "Info.plist"))
        guard let bundle = Bundle(url: root) else { throw CocoaError(.fileReadUnknown) }
        return Wording(bundle: bundle, locale: Locale(identifier: "vi_VN"))
    }

    // Every sentence of a String Catalog between marks: one without them never reached the reader's wording, or is not
    // in the catalog.
    public static func marked(catalog: URL) throws -> Wording {
        struct Catalog: Decodable {
            struct Entry: Decodable {}
            var strings: [String: Entry]
        }
        let keys = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: catalog)).strings.keys
        return try vietnamese(Dictionary(uniqueKeysWithValues: keys.map { ($0, "¿\($0)?") }))
    }

    public static func isMarked(_ words: String) -> Bool {
        words.contains("¿")
    }
}
