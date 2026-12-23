import Foundation
import OSMatesDomain
import OSMatesRemoteAPI

// Who sent a request: the certificate's key, and the device it is as the request comes in.
struct RemoteCaller: Sendable, Hashable {
    var key: DeviceTLSKey
    var device: DeviceListenerState.Device?
    var address: String

    @TaskLocal static var current: RemoteCaller?
    // The caller as its connection has it by now.
    @TaskLocal static var latest: (@Sendable () -> RemoteCaller?)?
    @TaskLocal static var reports: RemoteReports?
    // What osmatesd admitted this request as, for what it changes.
    @TaskLocal static var run: UUID?

    var kind: OperationRule.Caller {
        switch device?.kind {
        case nil: .anyone
        case .iPhone, .iPad: .device
        case .appleWatch: .watch
        case .mac: .mac
        }
    }

    // osmatesd's state brings the device a moment after its pairing says so, and its next request is as that device.
    static func untilPaired() async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while let latest = latest?(), latest.device == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
