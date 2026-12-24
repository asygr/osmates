import Foundation
import OSMatesDomain
import OSMatesRemoteAPI

// Who sent a request: a certificate's key with the device it is as the request comes in, or a browser at the tailnet
// name with the session its cookie is for.
struct RemoteCaller: Sendable, Hashable {
    enum Origin: Sendable, Hashable {
        case key(DeviceTLSKey, DeviceListenerState.Device?)
        case browser(BrowserSession?)
    }

    var origin: Origin
    var address: String

    init(key: DeviceTLSKey, device: DeviceListenerState.Device? = nil, address: String) {
        origin = .key(key, device)
        self.address = address
    }

    init(browser session: BrowserSession?, address: String) {
        origin = .browser(session)
        self.address = address
    }

    @TaskLocal static var current: RemoteCaller?
    // The caller as its connection has it by now.
    @TaskLocal static var latest: (@Sendable () -> RemoteCaller?)?
    @TaskLocal static var reports: RemoteReports?
    // What osmatesd admitted this request as, for what it changes.
    @TaskLocal static var run: UUID?

    var key: DeviceTLSKey? { if case .key(let key, _) = origin { key } else { nil } }

    var device: DeviceListenerState.Device? {
        get { if case .key(_, let device) = origin { device } else { nil } }
        set { if case .key(let key, _) = origin { origin = .key(key, newValue) } }
    }

    var isBrowser: Bool { if case .browser = origin { true } else { false } }

    var session: BrowserSession? { if case .browser(let session) = origin { session } else { nil } }

    // As osmatesd knows it. Nil for one it doesn't.
    var id: RemoteDeviceID? { device?.id ?? session?.passkey }

    var kind: OperationRule.Caller {
        if isBrowser { return session == nil ? .anyone : .browser }
        return switch device?.kind {
        case nil: .anyone
        case .iPhone, .iPad: .device
        case .appleWatch: .watch
        case .mac: .mac
        }
    }

    // Whether an operation is there at all on the way this caller came: a passkey signs nobody in on the devices' port,
    // and no device pairs at the page's.
    func reaches(_ rule: OperationRule) -> Bool {
        isBrowser ? rule.callers.contains(.browser) : !rule.callers.isSubset(of: [.anyone, .browser])
    }

    // osmatesd's state brings the device a moment after its pairing says so, and its next request is as that device.
    static func untilPaired() async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while let latest = latest?(), latest.device == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
