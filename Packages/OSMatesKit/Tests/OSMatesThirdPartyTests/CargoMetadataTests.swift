import Foundation
import OSMatesThirdParty
import Testing

// Fixtures: the agent's real `cargo metadata` and `cargo tree` for its three targets, trimmed, with the Mac's paths
// replaced.
@Suite struct CargoMetadataTests {
    static func linked(_ system: String) throws -> [String] {
        let fixture = { (name: String, type: String) in
            try Data(
                contentsOf: #require(Bundle.module.url(forResource: "Fixtures/\(name)-\(system)", withExtension: type)))
        }
        return try CargoMetadata.decoded(from: fixture("cargo-metadata", "json"))
            .linkedPackages(tree: String(decoding: fixture("cargo-tree", "txt"), as: UTF8.self)).map(\.name)
    }

    static func crate(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: "Fixtures/crates/\(name)", withExtension: nil))
    }

    static let windowsOnly = [
        "windows", "windows-collections", "windows-core", "windows-future", "windows-link", "windows-numerics",
        "windows-result", "windows-strings", "windows-sys", "windows-threading",
    ]

    static let common = [
        "block-buffer", "cfg-if", "cpufeatures", "crypto-common", "digest", "hybrid-array", "itoa", "memchr", "serde",
        "serde_core", "serde_json", "sha2", "typenum", "zmij",
    ]

    @Test func listsWhatEachSystemLinks() throws {
        let linux = try Self.linked("linux")

        #expect(try Self.linked("macos") == (Self.common + ["libc"]).sorted())
        #expect(try Self.linked("windows") == (Self.common + Self.windowsOnly).sorted())
        #expect(Set(linux).isSuperset(of: Self.common + ["libc", "png", "wayland-client", "zbus", "zvariant"]))
        // A dev-dependency, proc-macro crates and the agent itself.
        #expect(Set(linux).isDisjoint(with: ["wayland-server", "serde_derive", "zbus_macros", "osmates-agent"]))
        #expect(Set(linux).isDisjoint(with: Self.windowsOnly))
    }

    @Test func refusesACrateTheMetadataLacks() throws {
        let metadata = CargoMetadata(packages: [])

        #expect(throws: ThirdPartyError.missingInput("cargo metadata's libc v0.2.192")) {
            try metadata.linkedPackages(tree: "osmates-agent v0.2.0 (/agent)\nlibc v0.2.192\n")
        }
        #expect(throws: ThirdPartyError.missingInput("cargo tree's crates")) {
            try metadata.linkedPackages(tree: "")
        }
    }

    @Test func findsLicenseFilesBesideTheManifest() throws {
        let names = { (crate: String) in
            try CargoMetadata.licenseFiles(in: Self.crate(crate), licenseFile: nil, crate: crate).map(
                \.lastPathComponent)
        }

        #expect(try names("serde-1.0.229") == ["LICENSE-APACHE", "LICENSE-MIT"])
        #expect(try names("windows-link-0.2.1") == ["license-apache-2.0", "license-mit"])
        #expect(try names("memchr-2.8.3") == ["COPYING", "LICENSE-MIT", "UNLICENSE"])
    }

    @Test func failsForACrateWithoutLicenseFile() throws {
        let folder = try Self.crate("no-license-1.0.0")

        #expect(throws: ThirdPartyError.missingLicenseFile("no-license")) {
            try CargoMetadata.licenseFiles(in: folder, licenseFile: nil, crate: "no-license")
        }
    }

    @Test func readsLicenseFileFieldWhenSet() throws {
        let files = try CargoMetadata.licenseFiles(
            in: Self.crate("terms-only-1.0.0"), licenseFile: "docs/TERMS.txt", crate: "terms-only")

        #expect(files.map(\.lastPathComponent) == ["TERMS.txt"])
    }
}
