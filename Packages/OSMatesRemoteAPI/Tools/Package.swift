// swift-tools-version: 6.2
import PackageDescription

// What writes and checks the remote API's Swift code. On its own so that no program that links OSMatesRemoteAPI has the
// generator or the YAML parser among its packages (ADR-0262).
let package = Package(
    name: "OSMatesRemoteAPITools",
    platforms: [.macOS("26.4")],
    dependencies: [
        .package(url: "https://github.com/apple/swift-openapi-generator", exact: "1.14.4"),
        .package(url: "https://github.com/jpsim/Yams", exact: "6.4.1"),
    ],
    targets: [
        .target(name: "OSMatesContractRules", dependencies: ["Yams"]),
        .executableTarget(name: "contract-check", dependencies: ["OSMatesContractRules"]),
        // Stops a build at a document that breaks a rule, with the fault at the document.
        .plugin(name: "CheckContract", capability: .buildTool(), dependencies: ["contract-check"]),
        .testTarget(
            name: "OSMatesContractRulesTests", dependencies: ["OSMatesContractRules"], plugins: ["CheckContract"]),
    ]
)
