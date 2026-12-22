import OSMatesMobileApplication
import OSMatesMobileDomain
import Observation

@Observable
public final class AppModel {
    // The Macs of this device. They stay connected beside the demo.
    public let own: LibraryModel
    public private(set) var demo: LibraryModel?
    private let makeDemo: () throws -> MacLibrary
    private let service: any PairingService
    private let device: DeviceDescription

    public init(
        library: MacLibrary, service: any PairingService, device: DeviceDescription,
        makeDemo: @escaping () throws -> MacLibrary
    ) {
        own = LibraryModel(library: library)
        self.service = service
        self.device = device
        self.makeDemo = makeDemo
    }

    public var library: LibraryModel { demo ?? own }
    public var isDemo: Bool { demo != nil }

    public func start() { own.start() }

    public func startDemo() {
        guard demo == nil, let library = try? makeDemo() else { return }
        let model = LibraryModel(library: library)
        model.start()
        demo = model
    }

    public func leaveDemo() {
        guard let old = demo else { return }
        demo = nil
        Task { await old.stop() }
    }

    // Always for a real Mac.
    public func addMac() -> AddMacModel {
        AddMacModel(service: service) { [service, device, library = own.library] in
            MacPairing(service: service, library: library, device: device)
        }
    }

    public func enterBackground() async {
        await own.enterBackground()
        await demo?.enterBackground()
    }

    public func enterForeground() async {
        await own.enterForeground()
        await demo?.enterForeground()
    }
}
