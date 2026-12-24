// swift-tools-version: 6.2
import PackageDescription

let runtime = Target.Dependency.product(name: "OpenAPIRuntime", package: "swift-openapi-runtime")
let httpTypes = Target.Dependency.product(name: "HTTPTypes", package: "swift-http-types")

let package = Package(
    name: "OSMatesRemoteAPI",
    platforms: [.macOS("26.4"), .iOS(.v26), .watchOS(.v26)],
    products: [
        .library(name: "OSMatesRemoteAPI", targets: ["OSMatesRemoteAPI"]),
        .library(name: "OSMatesRemoteProtocol", targets: ["OSMatesRemoteProtocol"]),
        // Without the OpenAPI runtime: the process that serves the screen links nothing else of this package.
        .library(name: "OSMatesScreenWire", targets: ["OSMatesScreenWire"]),
        // For iOS, iPadOS and macOS. On watchOS it has no picture and no sound.
        .library(name: "OSMatesScreenViewer", targets: ["OSMatesScreenViewer"]),
        // The page for browsers, in the Mac's network process.
        .library(name: "OSMatesBrowserPage", targets: ["OSMatesBrowserPage"]),
        // For tests and the app's demo, never a program of the Mac.
        .library(name: "OSMatesFakeMac", targets: ["OSMatesFakeMac"]),
        // For tests: what the fake Mac and the real one both have to do.
        .library(name: "OSMatesRemoteContract", targets: ["OSMatesRemoteContract"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-openapi-runtime", exact: "1.13.4"),
        .package(url: "https://github.com/apple/swift-http-types", exact: "1.9.0"),
        .package(url: "https://github.com/apple/swift-http-structured-headers", exact: "1.7.1"),
    ],
    targets: [
        // Generated is written by make remote-api from openapi.yaml.
        .target(name: "OSMatesRemoteAPI", dependencies: [runtime, httpTypes]),
        .target(
            name: "OSMatesRemoteProtocol",
            dependencies: [
                "OSMatesRemoteAPI", runtime, httpTypes,
                .product(name: "RawStructuredFieldValues", package: "swift-http-structured-headers"),
            ]),
        .target(name: "OSMatesScreenWire"),
        .target(name: "OSMatesScreenViewer", dependencies: ["OSMatesScreenWire"]),
        // Its files are in the program itself, so there is no bundle beside it to read or change.
        .target(
            name: "OSMatesBrowserPage", path: "Browser", exclude: ["Tests"], resources: [.embedInCode("app")]),
        .target(
            name: "OSMatesFakeMac",
            dependencies: [
                "OSMatesRemoteAPI", "OSMatesRemoteProtocol", "OSMatesScreenViewer", "OSMatesScreenWire", runtime,
                httpTypes,
            ]),
        .target(name: "OSMatesRemoteContract", dependencies: ["OSMatesRemoteAPI", "OSMatesRemoteProtocol", runtime]),
        .testTarget(name: "OSMatesRemoteProtocolTests", dependencies: ["OSMatesRemoteProtocol"]),
        .testTarget(name: "OSMatesScreenWireTests", dependencies: ["OSMatesScreenWire"]),
        .testTarget(
            name: "OSMatesScreenViewerTests",
            dependencies: ["OSMatesFakeMac", "OSMatesScreenViewer", "OSMatesScreenWire"]),
        .testTarget(
            name: "OSMatesFakeMacTests",
            dependencies: [
                "OSMatesFakeMac", "OSMatesRemoteContract", "OSMatesRemoteProtocol", "OSMatesScreenViewer",
                "OSMatesScreenWire",
            ]),
    ]
)
