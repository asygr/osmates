import Foundation
import Testing

// OSMatesCore is one product, which lets every target import any of its modules: these rules hold the layers the
// manifests can't (ADR-0004, ADR-0220).
@Suite(.timeLimit(.minutes(1))) struct SharedModuleImportsTests {
    static let repository = DebugOnlySwitchTests.repository

    // Each rule's modules, and the folders that may import them.
    static let rules: [(modules: Set<String>, allowed: [String])] = [
        (
            ["OSMatesAPI", "OSMatesMCP"],
            [
                "OSMatesCLI", "OSMatesRemoteHelper", "\(kit)/OSMatesACP", "\(kit)/OSMatesMacClient",
                "\(kit)/OSMatesTesting",
            ]
        ),
        (
            ["OSMatesClients", "OSMatesContracts", "OSMatesXPC"],
            ["OSMates", "OSMatesWorker", "OSMatesDaemon", "OSMatesCLI", "OSMatesRemoteHelper"]
        ),
    ]
    static let kit = "Packages/OSMatesKit/Sources"
    static let programs = ["OSMates", "OSMatesWorker", "OSMatesDaemon", "OSMatesCLI", "OSMatesRemoteHelper"]
    static let edition = "Packages/OSMatesEdition/Sources/OSMatesEdition"

    // A launcher is an app osmatesd signs ad hoc, which may load no framework of OSMates' team: it links the wire and
    // the host alone, which link nothing else of OSMates (ADR-0220, ADR-0249 point 12). Each folder's modules of OSMates.
    static let launcher: [String: Set<String>] = [
        "Packages/OSMatesKit/Sources/OSMatesSeamlessWire": [],
        "Packages/OSMatesKit/Sources/OSMatesSeamlessHost": ["OSMatesSeamlessWire"],
        "OSMatesAppLauncher": ["OSMatesSeamlessHost", "OSMatesSeamlessWire"],
    ]

    // The modules a Swift file imports, with any attribute or access level before the import.
    static func imports(of text: String) -> Set<String> {
        let line =
            #/
            \s* (?: @[A-Za-z_]+ (?: \( [^)]* \) )? \s+ )*
            (?: (?: public | package | internal | private | fileprivate ) \s+ )?
            import \s+ (?: (?: struct | class | enum | protocol | func | var | let | typealias ) \s+ )?
            ( [A-Za-z_][A-Za-z0-9_]* ) .*
            /#
        return Set(text.split(separator: "\n").compactMap { $0.wholeMatch(of: line).map { String($0.output.1) } })
    }

    static func swiftFiles(in folder: URL) -> [URL] {
        FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
    }

    @Test func onlyTheseFoldersImportTheSurfacesAndTheTransport() throws {
        let kit = try FileManager.default.contentsOfDirectory(
            atPath: Self.repository.appending(path: Self.kit).path
        ).filter { !$0.hasPrefix(".") }.map { "\(Self.kit)/\($0)" }
        for folder in kit + Self.programs + [Self.edition] {
            let forbidden = Self.rules.filter { !$0.allowed.contains(folder) }
                .reduce(into: Set<String>()) { $0.formUnion($1.modules) }
            for file in Self.swiftFiles(in: Self.repository.appending(path: folder, directoryHint: .isDirectory)) {
                let outside = Self.imports(of: try String(contentsOf: file, encoding: .utf8)).intersection(forbidden)
                #expect(outside.isEmpty, "\(folder)/\(file.lastPathComponent) imports \(outside.sorted())")
            }
        }
    }

    // OSMatesPro is the edition's own private package.
    @Test func theEditionSeesTheDomainAndTheApplicationAlone() throws {
        let files = Self.swiftFiles(in: Self.repository.appending(path: Self.edition, directoryHint: .isDirectory))
        #expect(!files.isEmpty)
        for file in files {
            let outside = Self.imports(of: try String(contentsOf: file, encoding: .utf8))
                .filter { $0.hasPrefix("OSMates") }.subtracting(["OSMatesApplication", "OSMatesDomain", "OSMatesPro"])
            #expect(outside.isEmpty, "\(file.lastPathComponent) imports \(outside.sorted())")
        }
    }

    @Test func theLauncherReachesNoModuleOfOSMatesButTheWireAndTheHost() throws {
        for (folder, allowed) in Self.launcher {
            let files = Self.swiftFiles(in: Self.repository.appending(path: folder, directoryHint: .isDirectory))
            #expect(!files.isEmpty, "\(folder) has Swift sources")
            for file in files {
                let outside = Self.imports(of: try String(contentsOf: file, encoding: .utf8))
                    .filter { $0.hasPrefix("OSMates") || ["CLibTPMS", "CMuslCrypt", "CVirgl"].contains($0) }
                    .subtracting(allowed)
                #expect(outside.isEmpty, "\(folder)/\(file.lastPathComponent) imports \(outside.sorted())")
            }
        }
        let manifest = try String(
            contentsOf: Self.repository.appending(path: "Packages/OSMatesKit/Package.swift"), encoding: .utf8)
        #expect(manifest.contains(#".target(name: "OSMatesSeamlessWire"),"#))
        #expect(manifest.contains(#".target(name: "OSMatesSeamlessHost", dependencies: ["OSMatesSeamlessWire"]),"#))
        let project = try String(
            contentsOf: Self.repository.appending(path: "OSMates.xcodeproj/project.pbxproj"), encoding: .utf8)
        let target = try #require(
            project.firstMatch(of: /\/\* OSMatesAppLauncher \*\/ = \{\s*isa = PBXNativeTarget;(?<body>[^}]*)\};/))
        let products = try #require(target.body.firstMatch(of: /packageProductDependencies = \((?<list>[^)]*)\);/))
        let names = products.list.matches(of: /\/\* ([A-Za-z]+) \*\//).map { String($0.output.1) }
        #expect(names == ["OSMatesSeamlessHost", "OSMatesSeamlessWire"], "the launcher's target links \(names)")
        // A Debug build's program would load the code from `OSMates App.debug.dylib`, which keeps OSMates' team ID after
        // osmatesd signs the launcher ad hoc, so macOS refuses it at launch.
        let settings = project.components(separatedBy: "isa = XCBuildConfiguration;")
            .map { $0.components(separatedBy: "name = ").first ?? "" }
            .filter { $0.contains("PRODUCT_MODULE_NAME = OSMatesAppLauncher;") }
        #expect(settings.count == 2, "the launcher's Debug and Release settings")
        #expect(settings.allSatisfy { $0.contains("ENABLE_DEBUG_DYLIB = NO;") }, "the launcher builds one program")
    }

    // The fake Mac is for tests and the iPhone app's demo (ADR-0262). Of the app's modules, a Mac that is another's client
    // has the client and what is under it, and only the helper makes keys (ADR-0279). `osmatesd` and the worker have none.
    @Test func theMacHasOnlyTheClientOfTheMobileModules() throws {
        let client: Set<String> = [
            "OSMatesMobileApplication", "OSMatesMobileClient", "OSMatesMobileDevice", "OSMatesMobileDomain",
            "OSMatesMobileQuestions",
        ]
        let macClient = "\(Self.kit)/OSMatesMacClient"
        let allowed: [String: Set<String>] = [
            "OSMates": client, "OSMatesCLI": client, macClient: client,
            "OSMatesRemoteHelper": client.union(["OSMatesMobileKeys"]),
        ]
        let kit = try FileManager.default.contentsOfDirectory(
            atPath: Self.repository.appending(path: Self.kit).path
        ).filter { !$0.hasPrefix(".") }.map { "\(Self.kit)/\($0)" }
        let folders = Set(Self.programs).union(Self.launcher.keys).union(kit)
            .union(["Packages/OSMatesCore/Sources", "Packages/OSMatesEdition/Sources"])
        var scanned = 0
        for folder in folders.sorted() {
            for file in Self.swiftFiles(in: Self.repository.appending(path: folder, directoryHint: .isDirectory)) {
                scanned += 1
                let imported = Self.imports(of: try String(contentsOf: file, encoding: .utf8))
                let outside = imported.filter { $0 == "OSMatesFakeMac" || $0.hasPrefix("OSMatesMobile") }
                    .subtracting(allowed[folder] ?? [])
                #expect(outside.isEmpty, "\(folder)/\(file.lastPathComponent) imports \(outside.sorted())")
            }
        }
        #expect(scanned > 450, "the scan found the sources")
        for manifest in ["OSMatesCore", "OSMatesKit", "OSMatesEdition"] {
            let text = try String(
                contentsOf: Self.repository.appending(path: "Packages/\(manifest)/Package.swift"), encoding: .utf8)
            // Tests may link more, to pair with this Mac's listener or to open a fake Mac's screen.
            let sources = text.components(separatedBy: ".testTarget(")[0]
            #expect(!sources.contains("OSMatesFakeMac"), "\(manifest)")
            let linking = sources.components(separatedBy: ".target(")
                .filter { $0.contains("name: \"OSMatesMobile") }
            let expected = manifest == "OSMatesKit" ? 1 : 0
            #expect(
                linking.count == expected && linking.allSatisfy { $0.contains("name: \"OSMatesMacClient\"") },
                "\(manifest)")
        }
    }

    // What an Apple Watch app and extensions will share has no view and no UIKit, and the layers inside know no adapter.
    @Test func theMobileModulesKeepTheirLayers() throws {
        let allowed: [String: Set<String>] = [
            "OSMatesMobileDomain": [],
            // The viewer has the channel a link opens and the state a model shows (ADR-0268).
            "OSMatesMobileApplication": ["OSMatesMobileDomain", "OSMatesScreenViewer"],
            "OSMatesMobilePresentation": [
                "OSMatesMobileApplication", "OSMatesMobileDomain", "OSMatesScreenViewer", "OSMatesScreenWire",
            ],
        ]
        let sources = Self.repository.appending(path: "Packages/OSMatesMobile/Sources", directoryHint: .isDirectory)
        var scanned = 0
        for file in Self.swiftFiles(in: sources) {
            scanned += 1
            let module = file.deletingLastPathComponent().lastPathComponent
            let imported = Self.imports(of: try String(contentsOf: file, encoding: .utf8))
            #expect(imported.isDisjoint(with: ["SwiftUI", "UIKit", "WatchKit"]), "\(module)/\(file.lastPathComponent)")
            guard let allowed = allowed[module] else { continue }
            let outside = imported.filter { $0.hasPrefix("OSMates") }.subtracting(allowed)
            #expect(outside.isEmpty, "\(module)/\(file.lastPathComponent) imports \(outside.sorted())")
        }
        #expect(scanned > 30, "the scan found the sources")
    }

    // What a program links comes from the package's own manifest, so the tools' packages stay out of it (ADR-0262).
    @Test func theRemoteAPILinksNoGenerator() throws {
        let package = Self.repository.appending(path: "Packages/OSMatesRemoteAPI", directoryHint: .isDirectory)
        for file in ["Package.swift", "Package.resolved"] {
            let text = try String(contentsOf: package.appending(path: file), encoding: .utf8)
            #expect(text.contains("swift-openapi-runtime"), "\(file)")
            for tool in ["swift-openapi-generator", "Yams", "yams", ".package(path:"] {
                #expect(!text.contains(tool), "\(file) has \(tool)")
            }
        }
    }

    @Test func readsImportsAsSwiftWritesThem() {
        let text = """
            import Foundation
            @testable import OSMatesDomain
            public import OSMatesApplication
            @preconcurrency internal import OSMatesMCP
            import struct OSMatesAPI.APIReference
            // import OSMatesVision
            let text = "import OSMatesSSH"
            """
        #expect(
            Self.imports(of: text) == [
                "Foundation", "OSMatesDomain", "OSMatesApplication", "OSMatesMCP", "OSMatesAPI",
            ])
    }
}
