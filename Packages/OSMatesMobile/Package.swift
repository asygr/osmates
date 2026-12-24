// swift-tools-version: 6.2
import PackageDescription

let runtime = Target.Dependency.product(name: "OpenAPIRuntime", package: "swift-openapi-runtime")
let httpTypes = Target.Dependency.product(name: "HTTPTypes", package: "swift-http-types")
let api = Target.Dependency.product(name: "OSMatesRemoteAPI", package: "OSMatesRemoteAPI")
let remoteProtocol = Target.Dependency.product(name: "OSMatesRemoteProtocol", package: "OSMatesRemoteAPI")
let screenViewer = Target.Dependency.product(name: "OSMatesScreenViewer", package: "OSMatesRemoteAPI")
let screenWire = Target.Dependency.product(name: "OSMatesScreenWire", package: "OSMatesRemoteAPI")
let fakeMac = Target.Dependency.product(name: "OSMatesFakeMac", package: "OSMatesRemoteAPI")

let package = Package(
    name: "OSMatesMobile",
    // macOS for its tests, and for the client that OSMatesKit's OSMatesMacClient shares (ADR-0279).
    platforms: [.macOS("26.4"), .iOS(.v26), .watchOS(.v26)],
    products: [
        .library(name: "OSMatesMobileDomain", targets: ["OSMatesMobileDomain"]),
        .library(name: "OSMatesMobileApplication", targets: ["OSMatesMobileApplication"]),
        .library(name: "OSMatesMobileDevice", targets: ["OSMatesMobileDevice"]),
        .library(name: "OSMatesMobileKeys", targets: ["OSMatesMobileKeys"]),
        .library(name: "OSMatesMobileQuestions", targets: ["OSMatesMobileQuestions"]),
        .library(name: "OSMatesMobileClient", targets: ["OSMatesMobileClient"]),
        .library(name: "OSMatesMobileTerminal", targets: ["OSMatesMobileTerminal"]),
        .library(name: "OSMatesMobileDemo", targets: ["OSMatesMobileDemo"]),
        .library(name: "OSMatesMobilePresentation", targets: ["OSMatesMobilePresentation"]),
    ],
    dependencies: [
        .package(path: "../OSMatesRemoteAPI"),
        .package(url: "https://github.com/apple/swift-openapi-runtime", exact: "1.13.4"),
        .package(url: "https://github.com/apple/swift-openapi-urlsession", exact: "1.4.0"),
        .package(url: "https://github.com/apple/swift-http-types", exact: "1.9.0"),
        .package(url: "https://github.com/apple/swift-certificates.git", exact: "1.23.0"),
        .package(url: "https://github.com/apple/swift-nio.git", exact: "2.106.1"),
        .package(url: "https://github.com/apple/swift-nio-ssh.git", exact: "0.15.5"),
        .package(url: "https://github.com/apple/swift-asn1.git", exact: "1.8.0"),
    ],
    targets: [
        .target(name: "OSMatesMobileDomain"),
        .target(name: "OSMatesMobileApplication", dependencies: ["OSMatesMobileDomain", screenViewer]),
        .target(
            name: "OSMatesMobileDevice",
            dependencies: ["OSMatesMobileApplication", "OSMatesMobileDomain", remoteProtocol]),
        // Makes keys and their certificates. Apart, so that the Mac's app links no swift-certificates (ADR-0151).
        .target(
            name: "OSMatesMobileKeys",
            dependencies: [
                "OSMatesMobileApplication", "OSMatesMobileDevice", "OSMatesMobileDomain", remoteProtocol,
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
            ]),
        // Also all the notification extension links, with what is under it.
        .target(
            name: "OSMatesMobileQuestions",
            dependencies: [
                "OSMatesMobileApplication", "OSMatesMobileDevice", "OSMatesMobileDomain", api, remoteProtocol,
            ]),
        .target(
            name: "OSMatesMobileClient",
            dependencies: [
                "OSMatesMobileApplication", "OSMatesMobileDevice", "OSMatesMobileDomain", "OSMatesMobileQuestions", api,
                remoteProtocol, runtime, httpTypes, screenViewer, screenWire,
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
            ]),
        // SSH in the app, apart so that nothing else links it.
        .target(
            name: "OSMatesMobileTerminal",
            dependencies: [
                "OSMatesMobileApplication", "OSMatesMobileDevice", "OSMatesMobileDomain", screenViewer, screenWire,
                .product(name: "NIOCore", package: "swift-nio"), .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
            ]),
        .target(
            name: "OSMatesMobileDemo",
            dependencies: [
                "OSMatesMobileApplication", "OSMatesMobileClient", "OSMatesMobileDevice", "OSMatesMobileDomain",
                "OSMatesMobileKeys", "OSMatesMobileQuestions", "OSMatesMobileTerminal",
                .product(name: "NIOCore", package: "swift-nio"), .product(name: "NIOSSH", package: "swift-nio-ssh"),
                api, fakeMac, remoteProtocol, runtime, screenViewer,
            ],
            resources: [.process("Resources")]),
        .target(
            name: "OSMatesMobilePresentation",
            dependencies: ["OSMatesMobileApplication", "OSMatesMobileDomain", screenViewer, screenWire],
            swiftSettings: [.defaultIsolation(MainActor.self)]),
        // For this package's tests alone.
        .target(
            name: "OSMatesMobileTesting",
            dependencies: [
                "OSMatesMobileApplication", "OSMatesMobileDomain", "OSMatesMobileQuestions", fakeMac, remoteProtocol,
                screenViewer, screenWire,
            ]),
        .testTarget(
            name: "OSMatesMobileApplicationTests",
            dependencies: ["OSMatesMobileApplication", "OSMatesMobileDomain", "OSMatesMobileTesting"]),
        .testTarget(
            name: "OSMatesMobileClientTests",
            dependencies: [
                "OSMatesMobileClient", "OSMatesMobileDemo", "OSMatesMobileDevice", "OSMatesMobileKeys",
                "OSMatesMobileQuestions", "OSMatesMobileTerminal", "OSMatesMobileTesting", api, fakeMac,
                remoteProtocol, runtime, httpTypes, screenViewer, screenWire,
            ]),
        .testTarget(
            name: "OSMatesMobilePresentationTests",
            dependencies: [
                "OSMatesMobileApplication", "OSMatesMobileClient", "OSMatesMobileDemo", "OSMatesMobileDomain",
                "OSMatesMobilePresentation", "OSMatesMobileTesting", fakeMac, screenViewer, screenWire,
            ],
            swiftSettings: [.defaultIsolation(MainActor.self)]),
    ]
)
