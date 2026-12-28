import Foundation
import OSMatesAPI
import OSMatesDomain
import OSMatesMCP
import Testing

// Nothing a person or an agent reads names Android while OSMates doesn't offer it (ADR-0296 point 9).
@Suite(.timeLimit(.minutes(1))) struct AndroidOfferTests {
    static let reference = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "docs/reference")

    static let words = ["android", "install-app", "install_app", "installedapp", "appinstall", "uiautomator", "apk"]

    static func names(_ text: String) -> [String] {
        let text = text.lowercased()
        return words.filter(text.contains)
    }

    @Test(.enabled(if: !GuestOperatingSystem.offersAndroid)) func theReferenceNamesNoAndroid() throws {
        let paths = try FileManager.default.subpathsOfDirectory(atPath: Self.reference.path)
            .filter { $0.hasSuffix(".json") }
        #expect(paths.count > 100)
        for path in paths {
            let text = try String(contentsOf: Self.reference.appending(path: path), encoding: .utf8)
            #expect(Self.names(path + text) == [], "\(path)")
        }
    }

    @Test func theToolsAndTheGuideNameAndroidOnlyWhenItIsOffered() throws {
        for offered in [false, true] {
            let tools = String(
                decoding: try JSONEncoder().encode(
                    VirtualMachineToolbox.tools(offersAndroid: offered).map {
                        JSONValue.object([
                            "name": .string($0.name), "title": .string($0.title),
                            "description": .string($0.description),
                            "input": $0.inputSchema,
                        ])
                    }), as: UTF8.self)
            #expect(Self.names(tools).isEmpty != offered)
            #expect(Self.names(VirtualMachineToolbox.guide(offersAndroid: offered)).isEmpty != offered)
        }
        let offered = GuestOperatingSystem.offersAndroid
        #expect(VirtualMachineToolbox.guide == VirtualMachineToolbox.guide(offersAndroid: offered))
        #expect(VirtualMachineToolbox.operations.keys.contains("vm_install_app") == offered)
    }

    @Test func theSchemasNameAndroidOnlyWhenItIsOffered() throws {
        for offered in [false, true] {
            let types = TypeSchema(context: .mcp, offersAndroid: offered)
            for type in [MachineDetails.self, JobStatus.self, SnapshotRecord.self] as [any Decodable.Type] {
                let schema = types.document(try types.schema(for: type))
                let text = String(decoding: try JSONEncoder().encode(schema), as: UTF8.self)
                #expect(Self.names(text).isEmpty != offered, "\(type)")
            }
        }
    }
}
