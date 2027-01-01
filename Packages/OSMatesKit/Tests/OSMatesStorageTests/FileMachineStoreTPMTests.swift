import CryptoKit
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesStorage
import Testing

// A bundle's TPM state sealed in place, copied to a clone sealed again, and removed (ADR-0260 points 16 and 17).
extension FileMachineStoreTests {
    static let permanent = Data("libtpms permanent".utf8)
    static let volatile = Data("libtpms volatile".utf8)

    func permanentFile(in folder: URL) -> URL {
        folder.appending(path: TPMStateFile.fileName(TPMStateFile.permanentName))
    }

    // An earlier build's files: the bundle's and a snapshot's state, and a suspension's volatile state.
    func machineWithPlainTPM() async throws -> (MachineConfiguration, MachineBundle, SnapshotFiles) {
        let configuration = configuration()
        let bundle = try await store.create(configuration, rootDiskFrom: baseImage, seed: seed)
        let snapshot = bundle.snapshot(UUID())
        for folder in [bundle.tpmState, snapshot.tpmState] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try TPMStateFile.plainFile(Self.permanent).write(to: permanentFile(in: folder))
        }
        try FileManager.default.createDirectory(at: bundle.suspension.url, withIntermediateDirectories: true)
        let plist: [String: Any] = ["devices": [["tpm": ["volatileState": Self.volatile, "offset": 0]]]]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
            .write(to: bundle.suspension.savedState.machineState)
        return (configuration, bundle, snapshot)
    }

    func volatileState(in plist: URL) throws -> Data? {
        let tree = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
        let devices = (tree as? [String: Any])?["devices"] as? [[String: Any]]
        return (devices?.first?["tpm"] as? [String: Any])?["volatileState"] as? Data
    }

    @Test func sealsAnEarlierBuildsTPMStateInPlace() async throws {
        let (configuration, bundle, snapshot) = try await machineWithPlainTPM()
        #expect(
            try await store.tpmFiles(in: bundle) == TPMFiles(hasPermanentState: true, hasSealedState: false, plain: 3))
        let seal = TPMSeal(key: SymmetricKey(size: .bits256), machine: configuration.id)

        try await store.sealPlainTPMState(in: bundle, with: seal)

        #expect(try await store.tpmFiles(in: bundle) == TPMFiles(hasPermanentState: true, hasSealedState: true))
        for folder in [bundle.tpmState, snapshot.tpmState] {
            let file = try Data(contentsOf: permanentFile(in: folder))
            #expect(try TPMStateFile.opened(file, named: TPMStateFile.permanentName, with: seal) == Self.permanent)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["tpm2-00.permall"])
        }
        let volatile = try #require(try volatileState(in: bundle.suspension.savedState.machineState))
        #expect(try TPMStateFile.opened(volatile, named: TPMStateFile.volatileName, with: seal) == Self.volatile)
        #expect(try await store.permanentTPMState(in: bundle) == Data(contentsOf: permanentFile(in: bundle.tpmState)))
    }

    // The identifier is in each file's associated data, so a clone's copy is sealed again with its own key.
    @Test func aClonesCopyIsSealedAgainWithItsKey() async throws {
        let (source, bundle, _) = try await machineWithPlainTPM()
        let sourceSeal = TPMSeal(key: SymmetricKey(size: .bits256), machine: source.id)
        try await store.sealPlainTPMState(in: bundle, with: sourceSeal)
        let copy = configuration(name: "copy")
        let cloneSeal = TPMSeal(key: SymmetricKey(size: .bits256), machine: copy.id)

        let clone = try await store.clone(
            copy, from: source.id, files: nil, seed: nil, outOfBackups: false,
            tpm: TPMCopy(source: sourceSeal, clone: cloneSeal, keyProtector: Data("{}".utf8)))

        let file = try Data(contentsOf: permanentFile(in: clone.tpmState))
        #expect(try TPMStateFile.opened(file, named: TPMStateFile.permanentName, with: cloneSeal) == Self.permanent)
        #expect(throws: TPMStateFile.Problem.unopened) {
            try TPMStateFile.opened(file, named: TPMStateFile.permanentName, with: sourceSeal)
        }
        #expect(try await store.keyProtector(in: clone) == Data("{}".utf8))
        #expect(!FileManager.default.fileExists(atPath: clone.snapshots.path))
    }

    @Test func aCloneWithANewTPMGetsNoneOfItsSources() async throws {
        let (source, _, _) = try await machineWithPlainTPM()

        let clone = try await store.clone(
            configuration(name: "fresh"), from: source.id, files: nil, seed: nil, outOfBackups: false)

        #expect(!FileManager.default.fileExists(atPath: clone.tpmState.path))
        #expect(try await store.keyProtector(in: clone) == nil)
    }

    // A source whose key this Mac can't open has nothing to copy.
    @Test func aCopyWithoutTheSourcesKeyFails() async throws {
        let (source, bundle, _) = try await machineWithPlainTPM()
        try await store.sealPlainTPMState(
            in: bundle, with: TPMSeal(key: SymmetricKey(size: .bits256), machine: source.id))
        let copy = configuration(name: "copy")

        await #expect(throws: StorageError.self) {
            try await store.clone(
                copy, from: source.id, files: nil, seed: nil, outOfBackups: false,
                tpm: TPMCopy(
                    source: nil, clone: TPMSeal(key: SymmetricKey(size: .bits256), machine: copy.id),
                    keyProtector: Data()))
        }
        #expect(try await store.machines().map(\.id) == [source.id])
    }

    @Test func removesTheBundlesStateOrEverything() async throws {
        let (_, bundle, snapshot) = try await machineWithPlainTPM()
        try await store.writeKeyProtector(Data("{}".utf8), in: bundle)
        try await store.keepReplacedKeyProtector(Data("[]".utf8), in: bundle)

        try await store.removeTPMState(in: bundle, everything: false)

        #expect(!FileManager.default.fileExists(atPath: bundle.tpmState.path))
        #expect(FileManager.default.fileExists(atPath: snapshot.tpmState.path))
        #expect(try await store.keyProtector(in: bundle) == Data("{}".utf8))
        #expect(try await store.replacedKeyProtector(in: bundle) == Data("[]".utf8))

        try await store.removeTPMState(in: bundle, everything: true)

        #expect(!FileManager.default.fileExists(atPath: snapshot.tpmState.path))
        #expect(try await store.keyProtector(in: bundle) == nil)
        #expect(try await store.replacedKeyProtector(in: bundle) == nil)
    }

    // Two starts at once keep the protector that landed first.
    @Test func aKeyProtectorIsCreatedOnlyWhereNoneIs() async throws {
        let (_, bundle, _) = try await machineWithPlainTPM()

        #expect(try await store.createKeyProtector(Data("first".utf8), in: bundle))
        #expect(try await !store.createKeyProtector(Data("second".utf8), in: bundle))

        #expect(try await store.keyProtector(in: bundle) == Data("first".utf8))
        let names = try FileManager.default.contentsOfDirectory(atPath: bundle.url.path)
        #expect(!names.contains { $0.hasSuffix(".writing") }, "\(names)")
    }

    // The first one replaced stays, since its keys sealed the oldest snapshots' states.
    @Test func keepsTheFirstKeyProtectorANewTPMReplaced() async throws {
        let (_, bundle, _) = try await machineWithPlainTPM()

        try await store.keepReplacedKeyProtector(Data("first".utf8), in: bundle)
        try await store.keepReplacedKeyProtector(Data("second".utf8), in: bundle)

        #expect(try await store.replacedKeyProtector(in: bundle) == Data("first".utf8))
        try await store.removeReplacedKeyProtector(in: bundle)
        #expect(try await store.replacedKeyProtector(in: bundle) == nil)
    }

    // What the replaced key sealed opens with the current key after, and what it didn't seal stays as it is.
    @Test func sealsAgainWhatTheOldKeyOpens() async throws {
        let (configuration, bundle, snapshot) = try await machineWithPlainTPM()
        let old = TPMSeal(key: SymmetricKey(size: .bits256), machine: configuration.id)
        let new = TPMSeal(key: SymmetricKey(size: .bits256), machine: configuration.id)
        try await store.sealPlainTPMState(in: bundle, with: old)
        let current = try TPMStateFile.sealed(Self.permanent, named: TPMStateFile.permanentName, with: new)
        try current.write(to: permanentFile(in: bundle.tpmState))

        #expect(try await store.resealTPMState(in: bundle, from: old, to: new) == 2, "the snapshot's and the volatile")

        let file = try Data(contentsOf: permanentFile(in: snapshot.tpmState))
        #expect(try TPMStateFile.opened(file, named: TPMStateFile.permanentName, with: new) == Self.permanent)
        #expect(try Data(contentsOf: permanentFile(in: bundle.tpmState)) == current)
        let volatile = try #require(try volatileState(in: bundle.suspension.savedState.machineState))
        #expect(try TPMStateFile.opened(volatile, named: TPMStateFile.volatileName, with: new) == Self.volatile)
    }

    // An earlier release's spec file may name any folder; its key protector goes in it, so two in one folder keep one
    // each, and nothing beside it counts.
    @Test func aSpecFilesTPMFolderIsItsOwn() async throws {
        let (configuration, bundle, _) = try await machineWithPlainTPM()
        let state = root.appending(path: "vms/win/state", directoryHint: .isDirectory)
        let other = root.appending(path: "vms/win/other", directoryHint: .isDirectory)
        for folder in [state, other] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try TPMStateFile.plainFile(Self.permanent).write(to: permanentFile(in: folder))
        }
        let spec = MachineBundle(tpmFolder: state)

        #expect(
            try await store.tpmFiles(in: spec) == TPMFiles(hasPermanentState: true, hasSealedState: false, plain: 1))
        try await store.sealPlainTPMState(
            in: spec, with: TPMSeal(key: SymmetricKey(size: .bits256), machine: configuration.id))
        #expect(try await store.createKeyProtector(Data("{}".utf8), in: spec))

        #expect(FileManager.default.fileExists(atPath: state.appending(path: "key-protector.json").path))
        #expect(try await store.keyProtector(in: MachineBundle(tpmFolder: other)) == nil)
        #expect(try await store.tpmFiles(in: MachineBundle(tpmFolder: other)).plain == 1)
        #expect(try await store.tpmFiles(in: bundle).plain == 3, "the bundle's own are untouched")
    }

    @Test func aSpecFilesNewTPMFolderIsMadeForItsKeyProtector() async throws {
        let spec = MachineBundle(tpmFolder: root.appending(path: "vms/new/tpm", directoryHint: .isDirectory))

        #expect(try await store.createKeyProtector(Data("{}".utf8), in: spec))

        #expect(try await store.keyProtector(in: spec) == Data("{}".utf8))
    }
}
