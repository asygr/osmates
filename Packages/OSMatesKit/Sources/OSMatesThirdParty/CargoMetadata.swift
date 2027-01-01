import Foundation

// `cargo metadata --format-version 1 --filter-platform <triple>`; format 1 may gain fields, so only these are read.
public struct CargoMetadata: Decodable, Sendable {
    public struct Package: Decodable, Hashable, Sendable {
        public var id: String
        public var name: String
        public var version: String
        public var license: String?
        public var licenseFile: String?
        public var manifestPath: String

        enum CodingKeys: String, CodingKey {
            case id, name, version, license
            case licenseFile = "license_file"
            case manifestPath = "manifest_path"
        }
    }

    public var packages: [Package]

    public init(packages: [Package]) {
        self.packages = packages
    }

    public static func decoded(from data: Data) throws -> CargoMetadata {
        try JSONDecoder().decode(CargoMetadata.self, from: data)
    }

    // What `cargo tree -e normal,no-proc-macro` links, in `{p}` lines. The metadata's own graph also holds the
    // dev-dependencies, and can't tell a crate linked on one system from one only its tests take.
    public func linkedPackages(tree: String) throws -> [Package] {
        let packages = Dictionary(
            self.packages.map { ("\($0.name) v\($0.version)", $0) }, uniquingKeysWith: { first, _ in first })
        let lines = tree.split(separator: "\n").map { $0.split(separator: " ").prefix(2).joined(separator: " ") }
        guard let root = lines.first else { throw ThirdPartyError.missingInput("cargo tree's crates") }
        return try Set(lines).subtracting([root]).map { line in
            guard let package = packages[line] else { throw ThirdPartyError.missingInput("cargo metadata's \(line)") }
            return package
        }.sorted { ($0.name, $0.version) < ($1.name, $1.version) }
    }

    public func crates(tree: String) throws -> [Crate] {
        try linkedPackages(tree: tree).map { package in
            let directory = URL(filePath: package.manifestPath).deletingLastPathComponent()
            let license: LicenseExpression
            if let declared = package.license {
                license = try LicenseExpression(cargo: declared)
            } else {
                license = .license("LicenseRef-crate-\(package.name)")
            }
            return Crate(
                name: package.name, version: package.version, license: license,
                notices: try Self.licenseFiles(in: directory, licenseFile: package.licenseFile, crate: package.name))
        }
    }

    public static func licenseFiles(in directory: URL, licenseFile: String?, crate: String) throws -> [URL] {
        let prefixes = ["LICENSE", "LICENCE", "UNLICENSE", "COPYING", "COPYRIGHT", "NOTICE"]
        let entries =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
        var found = entries.filter { entry in
            let name = entry.lastPathComponent.uppercased()
            return prefixes.contains { name.hasPrefix($0) }
                && (try? entry.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        if let licenseFile {
            let named = directory.appending(path: licenseFile).standardizedFileURL
            if FileManager.default.fileExists(atPath: named.path),
                !found.contains(where: { $0.standardizedFileURL == named })
            {
                found.append(named)
            }
        }
        guard !found.isEmpty else { throw ThirdPartyError.missingLicenseFile(crate) }
        return found.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

public struct Crate: Hashable, Sendable {
    public var name: String
    public var version: String
    public var license: LicenseExpression
    public var notices: [URL]

    public init(name: String, version: String, license: LicenseExpression, notices: [URL]) {
        self.name = name
        self.version = version
        self.license = license
        self.notices = notices
    }
}
