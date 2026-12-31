import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesImages
import OSMatesStorage
import OSMatesTesting

// osmatesd's use cases for an Android machine, in this process and on a library folder of its own: the store, the image
// cache and the reader's child are osmatesd's, and what reaches the Mac beyond that folder is a fake.
struct LibraryTrial {
    private let store: FileMachineStore
    private let supervisor: VirtualMachineSupervisor

    init(folder: URL, bootloader: URL? = nil) throws {
        let folder = folder.resolvingSymlinksInPath()
        guard !folder.path.hasPrefix(URL.libraryDirectory.resolvingSymlinksInPath().path + "/") else {
            throw ProbeError.usage("a trial's library is outside ~/Library")
        }
        guard let executable = Bundle.main.executableURL else { throw ProbeError.usage("no path of this program") }
        let store = FileMachineStore(
            library: folder.appending(path: "Machines", directoryHint: .isDirectory),
            sshConfiguration: folder.appending(path: "ssh_config"), androidBootloader: bootloader)
        self.store = store
        let library = MachineLibrary(
            store: store,
            images: ImageCache(
                directory: folder.appending(path: "Images", directoryHint: .isDirectory),
                unpacker: ImageUnpacker(executable: executable)),
            restoreImages: FakeRestoreImageCatalog(), secrets: FakeSecretStore(), hostNetwork: FakeHostNetwork(),
            bundleLock: FileBundleLock(), settings: FakeLibrarySettings(), hostLocale: FakeHostLocale(),
            importer: FakeMachineImporter(), exporter: FakeDiskExporter(), hostXcode: FakeHostXcode(),
            deviceKeys: FakeDeviceKeyStore(), offersAndroid: true, host: .fake, defaultUser: "me",
            sshCommand: FakeSSHKeys.command,
            personSSH: FakePersonSSHConfiguration(), macName: "trial", log: { print("library: \($0)") },
            discClones: folder.appending(path: "Discs", directoryHint: .isDirectory))
        supervisor = VirtualMachineSupervisor(
            networks: FakeNetworkProvider(), launcher: FakeWorkerLauncher(), library: library,
            hostNetwork: FakeHostNetwork(), processes: FakeProcessMonitor(running: []),
            processIdentifier: ProcessInfo.processInfo.processIdentifier, version: "trial")
    }

    // The spec the worker gets of a machine in a trial's library.
    static func spec(of bundle: MachineBundle) async throws -> VirtualMachineSpec {
        let folder = bundle.url.deletingLastPathComponent().deletingLastPathComponent()
        let trial = try LibraryTrial(folder: folder)
        let name = bundle.url.lastPathComponent
        guard
            let machine = try await trial.store.machines().first(where: {
                trial.store.bundle(for: $0.id).url.lastPathComponent == name
            })
        else { throw ProbeError.usage("no machine is recorded in \(bundle.url.path)") }
        return machine.spec(in: bundle)
    }

    func create(_ name: String, from zip: URL) async throws {
        var request = MachineRequest(template: .android, name: name)
        request.installationFileName = zip.lastPathComponent
        let started = ContinuousClock.now
        let machine = try await supervisor.createMachine(request, media: HandedSource(try handed(zip)))
        print("created in \(ContinuousClock.now - started)")
        describe(machine)
    }

    // `recordedBuild` goes into the machine's record first: the product refuses the build a machine has, and the trial
    // has one zip.
    func update(_ name: String, from zip: URL, recordedBuild: String?) async throws {
        if let recordedBuild {
            guard var machine = try await store.machines().first(where: { $0.name == name }) else {
                throw ProbeError.usage("no machine is named \(name)")
            }
            machine.source?.build = recordedBuild
            machine.source?.android?.build = recordedBuild
            try await store.update(machine)
            print("the record says build \(recordedBuild) now")
        }
        let started = ContinuousClock.now
        let machine = try await supervisor.updateAndroid(named: name, from: try handed(zip), job: JobID()) {
            print("update: \($0)")
        }
        print("updated in \(ContinuousClock.now - started)")
        describe(machine)
    }

    func clone(_ name: String, as copy: String) async throws {
        let id = try await supervisor.cloneMachine(CloneRequest(source: name, name: copy)).id
        guard let machine = try await store.machines().first(where: { $0.id == id }) else {
            throw ProbeError.usage("the clone has no record")
        }
        describe(machine)
    }

    // Without a snapshot's name, only lists them.
    func revert(_ name: String, to snapshot: String?) async throws {
        for taken in try await supervisor.snapshots(of: name, includingReclaimableBytes: false) {
            print("snapshot: \(taken.record.name)")
        }
        guard let snapshot else { return }
        _ = try await supervisor.revert(name, to: snapshot)
        guard let machine = try await store.machines().first(where: { $0.name == name }) else {
            throw ProbeError.usage("no machine is named \(name)")
        }
        describe(machine)
    }

    private func handed(_ zip: URL) throws -> HandedFile {
        HandedFile(handle: try FileHandle(forReadingFrom: zip), name: zip.lastPathComponent)
    }

    private func describe(_ machine: MachineConfiguration) {
        let bundle = store.bundle(for: machine.id)
        print("\(machine.name): \(bundle.url.path)")
        print("Android: \(machine.source?.android.map { "\($0)" } ?? "none")")
        MachineFolder(url: bundle.url).printSizes()
    }
}
