import Foundation
import OSMatesDomain
import OSMatesMacClient
import OSMatesMobileClient
import OSMatesPlatform
import OSMatesRemoteProtocol
import OSMatesXPC

extension OtherMacsClient {
    // Nil while this Mac reaches others over the device protocol.
    static func app(service: XPCVirtualMachineService) -> OtherMacsClient? {
        guard MacClientSwitch.isOn else { return nil }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return OtherMacsClient(
            service: service,
            agent: UserAgent(
                appVersion: Bundle.main.releaseVersion, model: SystemHostFacts().facts().model,
                system: "macOS \(system.majorVersion).\(system.minorVersion)"),
            reasons: LibraryFeed.Reasons(
                allow: {
                    String(localized: "allow this on “\($0)”", comment: "macOS puts “OSMates is trying to” before")
                },
                undo: {
                    String(
                        localized: "undo the agent’s session on “\($0)” of “\($1)”",
                        comment: "macOS puts “OSMates is trying to” before")
                },
                signIn: {
                    String(
                        localized: "sign in to “\($0)” of “\($1)”",
                        comment: "macOS puts “OSMates is trying to” before")
                },
                power: {
                    String(
                        localized: "change the power of “\($0)” of “\($1)”",
                        comment: "macOS puts “OSMates is trying to” before")
                }),
            reason: String(
                localized: "confirm this with your other Mac", comment: "macOS puts “OSMates is trying to” before"),
            lines: { LineSocket($0, limit: $1) }, screen: { SocketPairs.screen($0) })
    }
}
