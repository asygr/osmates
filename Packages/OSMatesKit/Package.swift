// swift-tools-version: 6.2
import PackageDescription

// Layers and dependency rules: docs/architecture.md and ADR-0004. The modules a helper shares with another program are
// OSMatesCore's, which every target here reaches through its one product (ADR-0220).
let core: Target.Dependency = .product(name: "OSMatesCore", package: "OSMatesCore")

let package = Package(
    name: "OSMatesKit",
    defaultLocalization: "en",
    platforms: [.macOS("26.4")],
    products: [
        // The worker's egress filter (ADR-0086).
        .library(name: "OSMatesEgress", targets: ["OSMatesEgress"]),
        // osmatesd's credential proxy and its authority (ADR-0160).
        .library(name: "OSMatesCredentialProxy", targets: ["OSMatesCredentialProxy"]),
        .library(name: "OSMatesVirtualization", targets: ["OSMatesVirtualization"]),
        // The ACP client of the person's own agent, which only the app links (ADR-0200).
        .library(name: "OSMatesACP", targets: ["OSMatesACP"]),
        // The creator's setup assistant on Apple's on-device model, which only the app links (ADR-0201).
        .library(name: "OSMatesLanguageModel", targets: ["OSMatesLanguageModel"]),
        .library(name: "OSMatesImages", targets: ["OSMatesImages"]),
        .library(name: "OSMatesGuestAgent", targets: ["OSMatesGuestAgent"]),
        // The guest channel of an Android machine, adbd's own protocol, which only the worker links.
        .library(name: "OSMatesADB", targets: ["OSMatesADB"]),
        .library(name: "OSMatesHypervisor", targets: ["OSMatesHypervisor"]),
        .library(name: "OSMatesFUSE", targets: ["OSMatesFUSE"]),
        // AccessoryAccess, the USB devices the person gives OSMates, which only the worker follows (ADR-0191).
        .library(name: "OSMatesAccessories", targets: ["OSMatesAccessories"]),
        // The IPP printer a Windows guest prints to, which only the worker links (ADR-0293).
        .library(name: "OSMatesPrinting", targets: ["OSMatesPrinting"]),
        // A machine's FIDO2 security key, CTAPHID and CTAP 2.1, which only the worker links (ADR-0199).
        .library(name: "OSMatesSecurityKey", targets: ["OSMatesSecurityKey"]),
        // virglrenderer on ANGLE's OpenGL ES on Metal, the renderer of accelerated Linux guests.
        .library(name: "OSMatesVirgl", targets: ["OSMatesVirgl"]),
        .library(name: "OSMatesPresentation", targets: ["OSMatesPresentation"]),
        // The words, symbols and views the app and the worker share, with their own String Catalog (ADR-0047 point 2).
        .library(name: "OSMatesInterface", targets: ["OSMatesInterface"]),
        .library(name: "OSMatesSBOM", targets: ["OSMatesSBOM"]),
        .library(name: "OSMatesAudio", targets: ["OSMatesAudio"]),
        .library(name: "OSMatesVideo", targets: ["OSMatesVideo"]),
        // The worker's end of the remote API's screens (ADR-0267).
        .library(name: "OSMatesScreen", targets: ["OSMatesScreen"]),
        // For the app only: no other process sends reports (ADR-0126).
        .library(name: "OSMatesReports", targets: ["OSMatesReports"]),
        // For the build tool osmates-sbom and the tests; no shipped target links it (ADR-0087).
        .library(name: "OSMatesThirdParty", targets: ["OSMatesThirdParty"]),
        // The fakes, and what the integration and UI tests read of the system's logs.
        .library(name: "OSMatesTesting", targets: ["OSMatesTesting"]),
        // The plans, bases and reports of the integration suites in Packages/OSMatesIntegration.
        .library(name: "OSMatesIntegrationSupport", targets: ["OSMatesIntegrationSupport"]),
        // For osmates-remoted only: no other program links SwiftNIO (ADR-0150).
        .library(name: "OSMatesRemote", targets: ["OSMatesRemote"]),
        // This Mac as a client of others' remote API, for the app, the command line and osmates-remoted (ADR-0279).
        .library(name: "OSMatesMacClient", targets: ["OSMatesMacClient"]),
        // What a seamless window host and the worker say, which a launcher links without OSMatesCore (ADR-0249).
        .library(name: "OSMatesSeamlessWire", targets: ["OSMatesSeamlessWire"]),
        // osmatesd's launchers of the guests' apps and their service, which only osmatesd links (ADR-0249).
        .library(name: "OSMatesLaunchers", targets: ["OSMatesLaunchers"]),
        // The Mac windows of a guest app's windows, in a launcher and in the worker; it carries the wire (ADR-0249).
        .library(name: "OSMatesSeamlessHost", targets: ["OSMatesSeamlessHost"]),
    ],
    dependencies: [
        .package(path: "../OSMatesCore"),
        // The app for iPhone and iPad, whose client of the remote API is the Mac's too (ADR-0279).
        .package(path: "../OSMatesMobile"),
        .package(path: "../OSMatesRemoteAPI"),
        .package(url: "https://github.com/apple/swift-nio.git", exact: "2.106.1"),
        .package(url: "https://github.com/apple/swift-nio-extras.git", exact: "1.35.6"),
        .package(url: "https://github.com/apple/swift-nio-transport-services.git", exact: "1.28.1"),
        // X509 pulls swift-crypto's CryptoExtras, which builds BoringSSL (ADR-0263).
        .package(url: "https://github.com/apple/swift-certificates.git", exact: "1.23.1"),
        .package(url: "https://github.com/apple/swift-asn1.git", exact: "1.8.1"),
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "5.4.0"),
        // The HTTP server under the remote API's generated handlers (ADR-0263).
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", exact: "2.30.0", traits: []),
        .package(url: "https://github.com/hummingbird-project/swift-openapi-hummingbird.git", exact: "2.1.0"),
        .package(url: "https://github.com/apple/swift-openapi-runtime", exact: "1.13.4"),
        .package(url: "https://github.com/apple/swift-http-types", exact: "1.9.0"),
        .package(url: "https://github.com/apple/swift-log.git", exact: "1.18.0"),
    ],
    targets: [
        .target(name: "OSMatesEgress", dependencies: [core]),
        // The strict HTTP/1.1 reader of what a guest sends, for the credential proxy and the printer.
        .target(name: "OSMatesHTTP", dependencies: [core]),
        .target(name: "OSMatesPrinting", dependencies: [core, "OSMatesHTTP"]),
        // TLS through Network and Security; swift-certificates and swift-asn1 build the authority's certificates and
        // revocation list, which Security does not (ADR-0160 point 6).
        .target(
            name: "OSMatesCredentialProxy",
            dependencies: [
                core, "OSMatesHTTP",
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
            ]),
        .target(name: "OSMatesVirtualization", dependencies: [core, "OSMatesGPU", "OSMatesScanout"]),
        // ACP's JSON-RPC over MCP's own JSON values and messages (ADR-0200).
        .target(name: "OSMatesACP", dependencies: [core]),
        // swift-asn1 and swift-certificates read a boot loader's signatures; osmatesd, the one program that links
        // Images, carries them for its credential authority already (ADR-0160, ADR-0167).
        .target(
            name: "OSMatesImages",
            dependencies: [
                core, "OSMatesAndroidDisks",
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
            ]),
        .target(name: "OSMatesGuestAgent", dependencies: [core]),
        .target(name: "OSMatesADB", dependencies: [core]),
        // An Android machine's disks: osmatesd makes them from a checked image, and the worker signs the one that holds
        // the machine's settings (ADR-0296).
        .target(name: "OSMatesAndroidDisks", dependencies: [core]),
        .target(
            name: "OSMatesHypervisor",
            dependencies: [core, "OSMatesAndroidDisks", "OSMatesGPU", "OSMatesScanout", "OSMatesTPM"]),
        .target(name: "OSMatesFUSE", dependencies: [core]),
        .target(name: "OSMatesAccessories", dependencies: [core]),
        .target(name: "OSMatesTPM", dependencies: [core, "CLibTPMS"]),
        .target(name: "OSMatesSecurityKey", dependencies: [core]),
        // The virtio GPU's protocol, and the virgl device over a renderer.
        .target(name: "OSMatesGPU", dependencies: [core]),
        // An accelerated GPU's scanout on a Metal layer and its reads, which both engines show (ADR-0157).
        .target(name: "OSMatesScanout", dependencies: [core, "OSMatesGPU"]),
        // EGL on ANGLE's Metal back end and virglrenderer's callbacks, in C, which fails on an API later than the
        // deployment target, as Swift does (ADR-0221).
        .target(
            name: "OSMatesVirglBridge", dependencies: ["CVirgl"],
            cSettings: [.treatWarning("unguarded-availability-new", as: .error)]),
        .target(name: "OSMatesVirgl", dependencies: [core, "OSMatesGPU", "OSMatesVirglBridge"]),
        .target(
            name: "OSMatesMacClient",
            dependencies: [
                core,
                .product(name: "OSMatesRemoteAPI", package: "OSMatesRemoteAPI"),
                .product(name: "OSMatesRemoteProtocol", package: "OSMatesRemoteAPI"),
                .product(name: "OSMatesScreenViewer", package: "OSMatesRemoteAPI"),
                .product(name: "OSMatesScreenWire", package: "OSMatesRemoteAPI"),
                .product(name: "OSMatesMobileApplication", package: "OSMatesMobile"),
                .product(name: "OSMatesMobileClient", package: "OSMatesMobile"),
                .product(name: "OSMatesMobileDevice", package: "OSMatesMobile"),
                .product(name: "OSMatesMobileDomain", package: "OSMatesMobile"),
                .product(name: "OSMatesMobileQuestions", package: "OSMatesMobile"),
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
            ]),
        // Foundation Models' on-device model and its tools, behind the MachineDrafter port (ADR-0201).
        .target(name: "OSMatesLanguageModel", dependencies: [core]),
        .target(
            name: "OSMatesPresentation",
            dependencies: [
                core, "OSMatesSBOM",
                .product(name: "OSMatesScreenViewer", package: "OSMatesRemoteAPI"),
                .product(name: "OSMatesScreenWire", package: "OSMatesRemoteAPI"),
            ]),
        .target(
            name: "OSMatesInterface",
            dependencies: [core, "OSMatesPresentation", "OSMatesSBOM"],
            resources: [.process("Resources")]),
        .target(name: "OSMatesSBOM", dependencies: [core]),
        // What runs on Core Audio's realtime threads, with function effects checked as errors: the SDK's realtime-safe
        // initializers are C and Objective-C only (ADR-0099). An API later than the deployment target fails the build
        // unless `@available` guards it, as Swift's do (ADR-0221).
        .target(
            name: "OSMatesAudioRealtime",
            cSettings: [
                .enableWarning("function-effects"), .treatWarning("function-effects", as: .error),
                .treatWarning("unguarded-availability-new", as: .error),
            ],
            linkerSettings: [.linkedFramework("AVFAudio")]),
        .target(name: "OSMatesAudio", dependencies: [core, "OSMatesAudioRealtime"]),
        // A recording's video, which the worker hands both engines (ADR-0101 point 13), and a view's picture (ADR-0174).
        .target(name: "OSMatesVideo", dependencies: [core]),
        // A device's screen, sound and input in the worker, over the canvas a machine's views share (ADR-0267).
        .target(
            name: "OSMatesScreen",
            dependencies: [
                core, "OSMatesVideo", .product(name: "OSMatesScreenWire", package: "OSMatesRemoteAPI"),
            ]),
        .target(name: "OSMatesReports", dependencies: [core]),
        // SwiftNIO on Network.framework, swift-certificates and Hummingbird, for osmates-remoted only (ADR-0150,
        // ADR-0263).
        .target(
            name: "OSMatesRemote",
            dependencies: [
                core,
                .product(name: "OSMatesBrowserPage", package: "OSMatesRemoteAPI"),
                .product(name: "OSMatesRemoteAPI", package: "OSMatesRemoteAPI"),
                .product(name: "OSMatesRemoteProtocol", package: "OSMatesRemoteAPI"),
                .product(name: "OSMatesScreenWire", package: "OSMatesRemoteAPI"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
                .product(name: "NIOTransportServices", package: "swift-nio-transport-services"),
                .product(name: "NIOHTTPTypes", package: "swift-nio-extras"),
                .product(name: "NIOHTTPTypesHTTP1", package: "swift-nio-extras"),
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HummingbirdCore", package: "hummingbird"),
                .product(name: "OpenAPIHummingbird", package: "swift-openapi-hummingbird"),
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
                .product(name: "Logging", package: "swift-log"),
            ]),
        .target(name: "OSMatesThirdParty", dependencies: [core, "OSMatesSBOM"]),
        // No other module of OSMates: a launcher links it alone (ADR-0249 point 12).
        .target(name: "OSMatesSeamlessWire"),
        .target(name: "OSMatesLaunchers", dependencies: [core, "OSMatesSeamlessWire"]),
        .target(name: "OSMatesSeamlessHost", dependencies: ["OSMatesSeamlessWire"]),
        // libtpms and OpenSSL's libcrypto, which scripts/build/build-libtpms.sh builds (ADR-0022).
        .binaryTarget(name: "CLibTPMS", path: "Frameworks/CLibTPMS.xcframework"),
        // virglrenderer and libepoxy; a bundle embeds ANGLE, the render server, the Vulkan loader and KosmicKrisp.
        .binaryTarget(name: "CVirgl", path: "Frameworks/CVirgl.xcframework"),
        .target(name: "OSMatesTesting", dependencies: [core, "OSMatesGPU", "OSMatesScanout"]),
        .target(name: "OSMatesIntegrationSupport", dependencies: [core]),
        // Helpers on Swift Testing, apart from OSMatesTesting: Xcode makes Testing unavailable to UI test bundles.
        .target(name: "OSMatesExpectations", dependencies: [core]),
        // Saves and restores a small machine's vCPUs and GIC across two processes with the engine's code (ADR-0064).
        // It imports OSMatesHypervisor for testing, so it builds in Debug; `make integration` signs it.
        .executableTarget(
            name: "OSMatesStateProbe", dependencies: ["OSMatesHypervisor", core],
            exclude: ["OSMatesStateProbe.entitlements"]),
        // Boots an Android image for virtual machines on the engine, outside the app. As the state probe, it builds in
        // Debug and is signed ad hoc.
        .executableTarget(
            name: "OSMatesAndroidProbe",
            dependencies: [
                "OSMatesAndroidDisks", "OSMatesEgress", "OSMatesHypervisor", "OSMatesImages", "OSMatesTesting", core,
            ],
            exclude: ["OSMatesAndroidProbe.entitlements"]),
        // osmatesd's unpacker child, which ImageUnpackerTests run as its parent does (ADR-0090).
        .executableTarget(name: "OSMatesUnpackerProbe", dependencies: ["OSMatesImages"]),
        // A process in an app whose bundle AppSignatureTests replace (ADR-0093).
        .executableTarget(name: "OSMatesSignatureProbe", dependencies: [core]),

        // JUnitReportTests reads the release soak's report too.
        .testTarget(
            name: "OSMatesDomainTests", dependencies: [core, "OSMatesIntegrationSupport", "OSMatesTesting"],
            resources: [.copy("Fixtures")]),
        .testTarget(name: "OSMatesApplicationTests", dependencies: [core, "OSMatesExpectations", "OSMatesTesting"]),
        .testTarget(
            name: "OSMatesXPCTests",
            dependencies: [core, "OSMatesExpectations", "OSMatesTesting"],
            resources: [.copy("Fixtures")]),
        .testTarget(
            name: "OSMatesMCPTests",
            dependencies: [core, "OSMatesExpectations", "OSMatesTesting"],
            resources: [.copy("Fixtures")]),
        .testTarget(name: "OSMatesClientsTests", dependencies: [core, "OSMatesExpectations", "OSMatesTesting"]),
        .testTarget(
            name: "OSMatesACPTests", dependencies: [core, "OSMatesACP", "OSMatesExpectations", "OSMatesTesting"]),
        .testTarget(name: "OSMatesStorageTests", dependencies: [core, "OSMatesExpectations", "OSMatesTesting"]),
        .testTarget(
            name: "OSMatesPlatformTests",
            dependencies: [core, "OSMatesExpectations", "OSMatesSignatureProbe", "OSMatesTesting"],
            resources: [.copy("Fixtures")]),
        .testTarget(name: "OSMatesProcessTests", dependencies: [core, "OSMatesExpectations"]),
        .testTarget(
            name: "OSMatesImagesTests",
            dependencies: [
                core, "OSMatesAndroidDisks", "OSMatesImages", "OSMatesExpectations", "OSMatesTesting",
                "OSMatesUnpackerProbe",
                .product(name: "SwiftASN1", package: "swift-asn1"),
            ],
            resources: [.copy("Fixtures")]),
        // Apart from the image suites, whose waits its work would starve on CI's 3 cores (testing.md).
        .testTarget(
            name: "OSMatesRoamingTests",
            dependencies: [core, "OSMatesExpectations", "OSMatesImages", "OSMatesTesting"]),
        .testTarget(
            name: "OSMatesHypervisorTests",
            dependencies: [
                "OSMatesAndroidDisks", "OSMatesHypervisor", "OSMatesExpectations", "OSMatesGPU", "OSMatesScanout",
                "OSMatesTesting",
            ]),
        .testTarget(name: "OSMatesAccessoriesTests", dependencies: [core, "OSMatesAccessories"]),
        // The renderer's tests load ANGLE from Frameworks.
        .testTarget(
            name: "OSMatesGPUTests", dependencies: [core, "OSMatesGPU", "OSMatesVirgl", "OSMatesTesting"]),
        .testTarget(
            name: "OSMatesVirtualizationTests",
            dependencies: [
                core, "OSMatesVirtualization", "OSMatesExpectations", "OSMatesGPU", "OSMatesScanout",
                "OSMatesTesting",
            ]),
        .testTarget(
            name: "OSMatesScanoutTests",
            dependencies: ["OSMatesScanout", "OSMatesExpectations", "OSMatesGPU", "OSMatesVirgl", "OSMatesTesting"]),
        .testTarget(name: "OSMatesVmnetTests", dependencies: [core, "OSMatesExpectations", "OSMatesTesting"]),
        .testTarget(
            name: "OSMatesEgressTests", dependencies: [core, "OSMatesEgress", "OSMatesExpectations", "OSMatesTesting"]),
        .testTarget(
            name: "OSMatesCredentialProxyTests",
            dependencies: [
                core, "OSMatesCredentialProxy", "OSMatesHTTP", "OSMatesTesting",
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
            ]),
        .testTarget(name: "OSMatesFUSETests", dependencies: [core, "OSMatesFUSE", "OSMatesTesting"]),
        .testTarget(
            name: "OSMatesTPMTests", dependencies: ["OSMatesTPM", "OSMatesExpectations", "OSMatesTesting"],
            resources: [.copy("Fixtures")]),
        .testTarget(
            name: "OSMatesSecurityKeyTests",
            dependencies: [core, "OSMatesSecurityKey", "OSMatesExpectations", "OSMatesTesting"]),
        .testTarget(
            name: "OSMatesPrintingTests",
            dependencies: [core, "OSMatesPrinting", "OSMatesExpectations", "OSMatesHTTP", "OSMatesTesting"]),
        .testTarget(name: "OSMatesVisionTests", dependencies: [core, "OSMatesTesting"]),
        .testTarget(name: "OSMatesLanguageModelTests", dependencies: [core, "OSMatesLanguageModel", "OSMatesTesting"]),
        .testTarget(
            name: "OSMatesPresentationTests",
            dependencies: [
                core, "OSMatesPresentation", "OSMatesExpectations", "OSMatesInterface", "OSMatesSBOM",
                "OSMatesTesting",
                .product(name: "OSMatesFakeMac", package: "OSMatesRemoteAPI"),
                .product(name: "OSMatesScreenViewer", package: "OSMatesRemoteAPI"),
                .product(name: "OSMatesScreenWire", package: "OSMatesRemoteAPI"),
            ]),
        .testTarget(
            name: "OSMatesInterfaceTests",
            dependencies: [
                core, "OSMatesInterface", "OSMatesExpectations", "OSMatesPresentation", "OSMatesTesting",
                .product(name: "OSMatesScreenViewer", package: "OSMatesRemoteAPI"),
            ]),
        .testTarget(
            name: "OSMatesGuestAgentTests",
            dependencies: [core, "OSMatesGuestAgent", "OSMatesExpectations", "OSMatesTesting"]),
        .testTarget(
            name: "OSMatesADBTests",
            dependencies: [core, "OSMatesADB", "OSMatesExpectations", "OSMatesTesting"]),
        .testTarget(name: "OSMatesTestingTests", dependencies: ["OSMatesTesting", "OSMatesExpectations"]),
        .testTarget(
            name: "OSMatesAPITests",
            dependencies: [core, "OSMatesTesting"],
            resources: [.copy("Fixtures")]),
        .testTarget(
            name: "OSMatesAudioTests", dependencies: [core, "OSMatesAudio", "OSMatesAudioRealtime"]),
        .testTarget(
            name: "OSMatesVideoTests", dependencies: [core, "OSMatesVideo", "OSMatesExpectations", "OSMatesTesting"]),
        .testTarget(
            name: "OSMatesScreenTests",
            dependencies: [
                core, "OSMatesScreen", "OSMatesVideo", "OSMatesExpectations", "OSMatesTesting",
                .product(name: "OSMatesScreenWire", package: "OSMatesRemoteAPI"),
            ]),
        .testTarget(name: "OSMatesSSHTests", dependencies: [core]),
        .testTarget(
            name: "OSMatesSBOMTests", dependencies: [core, "OSMatesSBOM"], resources: [.copy("Fixtures")]),
        .testTarget(
            name: "OSMatesRemoteTests",
            dependencies: [
                // The page's keys, commands and words are checked against the app's own.
                core, "OSMatesRemote", "OSMatesExpectations", "OSMatesInterface", "OSMatesMacClient",
                "OSMatesPresentation",
                // The way of a screen from its machine's worker to a viewer is measured whole.
                "OSMatesScreen", "OSMatesVideo", "OSMatesTesting",
                .product(name: "OSMatesRemoteAPI", package: "OSMatesRemoteAPI"),
                .product(name: "OSMatesRemoteContract", package: "OSMatesRemoteAPI"),
                .product(name: "OSMatesRemoteProtocol", package: "OSMatesRemoteAPI"),
                .product(name: "OSMatesMobileApplication", package: "OSMatesMobile"),
                .product(name: "OSMatesMobileClient", package: "OSMatesMobile"),
                .product(name: "OSMatesMobileDevice", package: "OSMatesMobile"),
                .product(name: "OSMatesMobileDomain", package: "OSMatesMobile"),
                .product(name: "OSMatesMobileKeys", package: "OSMatesMobile"),
                .product(name: "OSMatesMobileQuestions", package: "OSMatesMobile"),
                .product(name: "OSMatesScreenViewer", package: "OSMatesRemoteAPI"),
                .product(name: "OSMatesScreenWire", package: "OSMatesRemoteAPI"),
                .product(name: "NIOEmbedded", package: "swift-nio"),
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
            ]),
        .testTarget(name: "OSMatesReportsTests", dependencies: [core, "OSMatesReports", "OSMatesTesting"]),
        // No OSMatesCore, as the launcher has none.
        .testTarget(name: "OSMatesSeamlessTests", dependencies: ["OSMatesSeamlessHost", "OSMatesSeamlessWire"]),
        .testTarget(
            name: "OSMatesLaunchersTests",
            dependencies: [core, "OSMatesLaunchers", "OSMatesSeamlessWire"]),
        .testTarget(
            name: "OSMatesThirdPartyTests", dependencies: [core, "OSMatesThirdParty", "OSMatesSBOM"],
            resources: [.copy("Fixtures")]),
        .testTarget(
            name: "OSMatesIntegrationSupportTests",
            dependencies: [core, "OSMatesIntegrationSupport", "OSMatesTesting"]),
        // The checks of the repository's scripts, docs, release files and module imports, which test no module of
        // their own.
        .testTarget(name: "RepositoryChecks", dependencies: [core, "OSMatesTesting"], resources: [.copy("Fixtures")]),
    ]
)
