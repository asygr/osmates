import Foundation
import OSMatesDomain
import OSMatesTesting
import Testing

@testable import OSMatesImages

// Another app's machine folders around synthetic Windows 11, Linux and macOS disks (ADR-0117, ADR-0147).
@Suite(.timeLimit(.minutes(1))) struct MachineImportSurveyTests {
    static let windows = SyntheticDisk.windowsDisk()
    static let plainWindows = SyntheticDisk.windowsDisk(bitLocker: false)
    static let linux = SyntheticDisk.linuxDisk()
    static let mac = SyntheticDisk.macOSDisk()
    // An ASIF image's magic, which the survey tells it by; its blocks are never read.
    static let asif = Data("shdw".utf8) + Data(count: 64 << 10)

    func vmdk(_ disk: Data = windows, name: String, _ options: ImportFixtures.SparseOptions = .init()) -> Data {
        ImportFixtures.sparseVMDK(disk, name: name, options)
    }

    @Test func readsAVMXFolder() throws {
        let folder = try ImportTestFolder()
        try folder.write("Windows 11.vmx", ImportFixtures.vmx())
        try folder.write("Windows 11.vmdk", vmdk(name: "Windows 11.vmdk"))
        try folder.write("Windows 11.nvram", Data(count: 512))
        let found = try folder.survey()
        let survey = found.survey
        #expect(survey.layout == .vmx && survey.disk.file == "Windows 11.vmdk" && survey.disk.format == .vmdkSparse)
        #expect(survey.systemUUID?.uuidString == "B6D43842-9000-753E-9406-B310EAFA2B1E" && survey.uuidOrigin == .vmx)
        #expect(survey.cpuCount == 4 && survey.memorySize == 6 << 30 && survey.suggestedName == "Windows 11")
        #expect(survey.disk.controller == .nvme && survey.disk.sparseOnly && survey.bitLocker)
        let boot = try #require(survey.windowsBoot)
        #expect(boot.partition == 1 && boot.hasRemovableLoader && boot.bitLockerPartitions == [3])
        #expect(survey.system == .windows)
        #expect(survey.leftBehind.contains(.tpm(known: true)) && survey.leftBehind.contains(.guestTools))
        #expect(try found.disk.reader?.contents() == Self.windows)
    }

    @Test func readsAPlistBundle() throws {
        let folder = try ImportTestFolder()
        try folder.write("config.plist", ImportFixtures.machinePlist(drives: [.init("disk.img")]))
        try folder.write("Data/efi_vars.fd", Data(count: 4096))
        try folder.write("Data/disk.img", Self.windows)
        let survey = try folder.survey().survey
        #expect(survey.layout == .machinePlist && survey.disk.file == "Data/disk.img" && survey.disk.format == .raw)
        #expect(survey.uuidOrigin == .settingsPlist && survey.systemUUID != nil && survey.suggestedName == "Windows")
    }

    @Test func anInterfaceTheSettingsNameAndOSMatesDoesNotKnowIsUnknown() throws {
        let folder = try ImportTestFolder()
        try folder.write("Data/disk.img", Self.plainWindows)
        let interfaces: [(String, [ImportSurvey.PreparationNote])] = [("NVMe", []), ("USB", [.unknownController])]
        for (interface, notes) in interfaces {
            try folder.write(
                "config.plist", ImportFixtures.machinePlist(drives: [.init("disk.img", interface: interface)]))
            #expect(try folder.survey().survey.preparationNotes == notes, "\(interface)")
        }
    }

    // Its disk is sound: only its app's older layout keeps it from being found.
    @Test func aBundleFromBeforeItsAppsVersion4SaysToUpdateIt() throws {
        let folder = try ImportTestFolder()
        try folder.write("config.plist", ImportFixtures.olderMachinePlist())
        try folder.write("Images/disk-0.qcow2", SyntheticImages.qcow2(Self.windows))
        #expect(try folder.refusal() == .unsupported(.olderSettings))
    }

    @Test func readsAnHDDFolder() throws {
        let folder = try ImportTestFolder()
        try folder.write(
            "Windows.hdd/DiskDescriptor.xml",
            ImportFixtures.diskDescriptor(
                sectors: Self.windows.count / 512,
                images: [ImportFixtures.XMLImage(guid: ImportFixtures.topGUID, file: "disk.hds")]))
        try folder.write("Windows.hdd/disk.hds", ImportFixtures.expandingImage(Self.windows))
        let survey = try folder.survey().survey
        #expect(survey.layout == .hddFolder && survey.disk.format == .hddExpanding && survey.systemUUID == nil)
        #expect(survey.disk.file == "Windows.hdd/DiskDescriptor.xml")
        #expect(survey.preparationNotes == [.unknownController, .bitLocker])
    }

    func hdd(_ folder: ImportTestFolder, named name: String = "Windows.hdd", _ disk: Data = windows) throws {
        try folder.write(
            "\(name)/DiskDescriptor.xml",
            ImportFixtures.diskDescriptor(
                sectors: disk.count / 512,
                images: [ImportFixtures.XMLImage(guid: ImportFixtures.topGUID, file: "disk.hds")]))
        try folder.write("\(name)/disk.hds", ImportFixtures.expandingImage(disk))
    }

    // Any image of a .hdd folder is its disk: the base alone is an older state, and the top alone holds only changes.
    @Test func aChosenImageOfAnHDDFolderBringsItsCurrentState() throws {
        let base = ImportFixtures.XMLImage(guid: "{11111111-2222-3333-4444-555555555555}", file: "base.hds")
        let top = ImportFixtures.XMLImage(guid: ImportFixtures.topGUID, file: "top.hds", parent: base.guid)
        var current = Self.windows
        current.replaceSubrange(current.count - 65536..<current.count, with: Data(repeating: 0x77, count: 65536))
        var changes = ImportFixtures.ExpandingOptions()
        changes.clusters = [current.count / 65536 - 1]
        let folder = try ImportTestFolder()
        try folder.write(
            "DiskDescriptor.xml", ImportFixtures.diskDescriptor(sectors: current.count / 512, images: [base, top]))
        try folder.write("base.hds", ImportFixtures.expandingImage(Self.windows))
        try folder.write("top.hds", ImportFixtures.expandingImage(current, changes))
        for name in ["base.hds", "top.hds"] {
            let found = try folder.survey(chosen: name)
            #expect(found.survey.disk.file == "DiskDescriptor.xml" && found.survey.disk.snapshotsBelow == 1)
            #expect(try found.disk.reader?.contents() == current, "\(name)")
        }
        try folder.write("other.hds", ImportFixtures.expandingImage(Self.windows))
        #expect(try folder.survey(chosen: "other.hds").survey.disk.file == "other.hds")
    }

    // The machine's own .sav is its suspend state; one of a snapshot stays behind, and a .mem says nothing.
    @Test func aSuspendedMachineOfAnHDDFolderIsRefused() throws {
        let folder = try ImportTestFolder()
        try hdd(folder)
        try folder.write("Snapshots/{11111111-2222-3333-4444-555555555555}.sav", Data(count: 512))
        try folder.write("{22222222-2222-3333-4444-555555555555}.mem", Data(count: 512))
        let survey = try folder.survey().survey
        #expect(survey.savedStates == 1 && survey.leftBehind.contains(.savedStates(1)))
        try folder.write("Windows.SAV", Data(count: 512))
        #expect(try folder.refusal() == .suspended)
        #expect(try folder.walkedRefusal() == .suspended)
        let loose = try ImportTestFolder()
        try loose.write("disk.img", Self.linux)
        try loose.write("game.sav", Data(count: 512))
        #expect(try loose.refusal() == nil)
    }

    // MARK: - config.pvs beside .hdd folders (ADR-0117 point 3)

    @Test func aPVMFolderKeepsItsNameAndResources() throws {
        let folder = try ImportTestFolder()
        try hdd(folder)
        try folder.write("config.pvs", ImportFixtures.pvs(disks: [.init("Windows.hdd")]))
        let survey = try folder.survey().survey
        #expect(survey.layout == .hddFolder && survey.suggestedName == "Work PC")
        #expect(survey.cpuCount == 6 && survey.memorySize == 8 << 30)
        #expect(survey.disk.controller == .sata)
        #expect(survey.systemUUID == nil && survey.macAddress == nil, "its UUID isn't known to be SMBIOS's")
    }

    @Test func linuxFromAPVMFolderKeepsItsFirstCardsMAC() throws {
        let folder = try ImportTestFolder()
        try hdd(folder, named: "Debian.hdd", Self.linux)
        try folder.write(
            "config.pvs",
            ImportFixtures.pvs(
                disks: [.init("Debian.hdd", interface: 3)], macAddresses: ["001C42AB12CD", "001C42AB12CE"]))
        let survey = try folder.survey().survey
        #expect(survey.system == .linux && survey.macAddress == MACAddress("00:1c:42:ab:12:cd"))
        #expect(survey.disk.controller == .nvme)
    }

    // Without the settings, two disks that start a system are refused.
    @Test func theBootOrderPicksTheMachinesDisk() throws {
        let folder = try ImportTestFolder()
        try hdd(folder, named: "Data.hdd", Data(count: 1 << 20))
        try hdd(folder, named: "New.hdd")
        try hdd(folder, named: "Old.hdd")
        #expect(try folder.refusal() == .severalSystemDisks)
        let disks: [ImportFixtures.PVSDisk] = [.init("Old.hdd"), .init("Data.hdd"), .init("New.hdd")]
        try folder.write("config.pvs", ImportFixtures.pvs(disks: disks, boot: [2, 0]))
        let survey = try folder.survey().survey
        #expect(survey.disk.file == "New.hdd/DiskDescriptor.xml")
        #expect(survey.otherDisks.map(\.file) == ["Old.hdd/DiskDescriptor.xml", "Data.hdd/DiskDescriptor.xml"])
        // A disk it names that the folder lacks leaves the order unknown, as without the file.
        try folder.write(
            "config.pvs", ImportFixtures.pvs(disks: [.init("Gone.hdd")] + disks, boot: [0]))
        #expect(try folder.refusal() == .severalSystemDisks)
    }

    @Test func aDiskThePVMNamesElsewhereIsCounted() throws {
        let folder = try ImportTestFolder()
        try hdd(folder)
        try hdd(folder, named: "Unnamed.hdd", Data(count: 1 << 20))
        try folder.write(
            "config.pvs", ImportFixtures.pvs(disks: [.init("/Volumes/Elsewhere/data.hdd"), .init("Windows.hdd")]))
        let survey = try folder.survey().survey
        #expect(survey.disk.file == "Windows.hdd/DiskDescriptor.xml")
        #expect(survey.otherDisks.map(\.file) == ["Unnamed.hdd/DiskDescriptor.xml"])
        #expect(survey.leftBehind.contains(.otherDisks(OtherDisksBehind([], notInFolder: 1))))
    }

    @Test func aPVMFolderThatMovedFindsItsDisk() throws {
        let folder = try ImportTestFolder()
        try hdd(folder)
        for path in ["/Volumes/Elsewhere/Work PC.pvm/Windows.hdd", folder.root.path + "/Windows.hdd", "./Windows.hdd"] {
            try folder.write("config.pvs", ImportFixtures.pvs(disks: [.init(path)]))
            let survey = try folder.survey().survey
            #expect(survey.disk.controller == .sata, "\(path)")
            #expect(!survey.leftBehind.contains { if case .otherDisks = $0 { true } else { false } }, "\(path)")
        }
    }

    // The disks say enough without it, so whatever it holds, the import goes as if it were not there.
    @Test func aConfigPVSThatDoesNotReadStopsNothing() throws {
        let folder = try ImportTestFolder()
        try hdd(folder)
        let without = try folder.survey().survey
        let whole = ImportFixtures.pvs(disks: [.init("Windows.hdd")])
        let strange: [Data] = [
            Data(), Data("[System]\nBoot = c\n".utf8), whole.prefix(whole.count / 2), Data(count: (1 << 20) + 1),
            ImportFixtures.pvs(doctype: true), Data("<Machine/>".utf8),
            ImportFixtures.pvs(
                name: "", cpus: "0", memoryMiB: "-1", disks: [], boot: [7], macAddresses: ["nothing"]),
            ImportFixtures.pvs(name: nil, cpus: "99999999999999999999", memoryMiB: "67108865"),
            ImportFixtures.pvs(disks: Array(repeating: .init("Windows.hdd"), count: 65)),
        ]
        for (index, data) in strange.enumerated() {
            try folder.write("config.pvs", data)
            #expect(try folder.survey().survey == without, "\(index)")
        }
    }

    @Test func aLockOnConfigPVSIsNotARunningMachine() throws {
        let folder = try ImportTestFolder()
        try hdd(folder)
        try folder.write("config.pvs", ImportFixtures.pvs(disks: [.init("Windows.hdd")]))
        let holder = open(folder.root.appending(path: "config.pvs").path, O_RDONLY)
        try #require(holder >= 0)
        defer { close(holder) }
        try #require(flock(holder, LOCK_EX | LOCK_NB) == 0)
        #expect(try folder.refusal() == nil)
    }

    @Test func aChosenDiskIsImportedAndUnrelatedDisksStayOut() throws {
        let folder = try ImportTestFolder()
        try folder.write("a.vmdk", vmdk(name: "a.vmdk"))
        try folder.write("b.vmdk", vmdk(name: "b.vmdk"))
        #expect(try folder.refusal() == .severalSystemDisks)
        let survey = try folder.survey(chosen: "b.vmdk").survey
        #expect(survey.disk.file == "b.vmdk" && survey.layout == .disk)
        #expect(!survey.leftBehind.contains { if case .otherDisks = $0 { true } else { false } })
    }

    @Test func aChosenDeltaOverridesTheVMXsDiskAndKeepsItsUUID() throws {
        let folder = try ImportTestFolder()
        try folder.write("Windows 11.vmx", ImportFixtures.vmx())
        try folder.write("Windows 11.vmdk", vmdk(name: "Windows 11.vmdk"))
        var child = ImportFixtures.SparseOptions()
        child.cid = 0x2222_2222
        child.parentCID = 0x1234_5678
        child.parentHint = "Windows 11.vmdk"
        child.grains = []
        try folder.write("Windows 11-000001.vmdk", vmdk(name: "Windows 11-000001.vmdk", child))
        let survey = try folder.survey(chosen: "Windows 11-000001.vmdk").survey
        #expect(survey.disk.file == "Windows 11-000001.vmdk" && survey.disk.snapshotsBelow == 1)
        #expect(survey.systemUUID?.uuidString == "B6D43842-9000-753E-9406-B310EAFA2B1E")
    }

    @Test func aPartlyEncryptedVMXFindsItsDisksInTheFolder() throws {
        let folder = try ImportTestFolder()
        try folder.write("Windows 11.vmx", ImportFixtures.vmx(encrypted: true))
        try folder.write("Windows 11.vmdk", vmdk(name: "Windows 11.vmdk"))
        let survey = try folder.survey().survey
        #expect(survey.settingsEncrypted && survey.systemUUID == nil && survey.disk.file == "Windows 11.vmdk")
        #expect(survey.identityLine.contains("partly encrypted"))
    }

    @Test func encryptionLinesOverPlainDataAreReadAndOverRandomDataRefused() throws {
        var options = ImportFixtures.SparseOptions()
        options.encryptionLines = true
        let plain = try ImportTestFolder()
        try plain.write("disk.vmdk", vmdk(name: "disk.vmdk", options))
        #expect(try plain.survey(chosen: "disk.vmdk").survey.disk.file == "disk.vmdk")
        var random = Data(count: Self.windows.count)
        var state: UInt64 = 7
        for index in 0..<random.count {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            random[index] = UInt8(truncatingIfNeeded: state >> 33)
        }
        let encrypted = try ImportTestFolder()
        try encrypted.write("disk.vmdk", vmdk(random, name: "disk.vmdk", options))
        #expect(try encrypted.refusal(chosen: "disk.vmdk") == .encrypted)
    }

    @Test func lockFoldersAndSuspendStatesAreRefused() throws {
        let open = try ImportTestFolder()
        try open.write("Windows 11.vmx", ImportFixtures.vmx())
        try open.write("Windows 11.vmdk", vmdk(name: "Windows 11.vmdk"))
        try open.folder("Windows 11.vmx.lck")
        #expect(try open.refusal() == .stillOpen(file: "Windows 11.vmx.lck"))
        let suspended = try ImportTestFolder()
        try suspended.write("Windows 11.vmx", ImportFixtures.vmx(checkpoint: "Windows 11-1.vmss"))
        try suspended.write("Windows 11.vmdk", vmdk(name: "Windows 11.vmdk"))
        try suspended.write("Windows 11-1.vmss", Data(count: 512))
        #expect(try suspended.refusal() == .suspended)
    }

    // A snapshot whose entry holds a machine's state is kept as qcow2 keeps it, and stays behind with its count.
    @Test func aQCOW2SavedStateIsCountedNotRefused() throws {
        var file = SyntheticImages.qcow2(Self.windows)
        let table = file.count
        var entry = Data(count: 48)
        entry[13] = 1
        entry[15] = 5
        entry.replaceSubrange(32..<36, with: [0, 0x10, 0, 0])
        entry.replaceSubrange(40..<46, with: Data("1saved".utf8))
        file.append(entry + Data(count: (1 << 16) - entry.count))
        file.replaceSubrange(60..<64, with: [0, 0, 0, 1])
        file.replaceSubrange(64..<72, with: withUnsafeBytes(of: UInt64(table).bigEndian, Array.init))
        let folder = try ImportTestFolder()
        try folder.write("disk.qcow2", file)

        let survey = try folder.survey().survey
        #expect(survey.disk.format == .qcow2 && survey.disk.file == "disk.qcow2")
        #expect(survey.savedStates == 1 && survey.disk.snapshotsBelow == 1)
        #expect(survey.leftBehind.contains(.savedStates(1)) && survey.leftBehind.contains(.snapshots(1)))
    }

    // Monolithic sparse files name their parents in the descriptors they embed: the chain's top is the current state,
    // which a VMX whose device keys are encrypted does not name, and sorted names would not find.
    func sparseChain(_ folder: ImportTestFolder, deltas: [String], branching: Bool = false) throws {
        try folder.write("Windows 11.vmdk", vmdk(name: "Windows 11.vmdk"))
        var parent = (name: "Windows 11.vmdk", cid: UInt32(0x1234_5678))
        for (index, name) in deltas.enumerated() {
            var child = ImportFixtures.SparseOptions()
            child.cid = 0x2222_2222 + UInt32(index)
            child.parentCID = parent.cid
            child.parentHint = parent.name
            child.grains = [0]
            try folder.write(name, vmdk(name: name, child))
            if !branching { parent = (name, child.cid) }
        }
    }

    @Test func aPartlyEncryptedVMXImportsTheTopOfASparseChain() throws {
        let folder = try ImportTestFolder()
        try folder.write("Windows 11.vmx", ImportFixtures.vmx(encrypted: true))
        try sparseChain(folder, deltas: ["Windows 11-000001.vmdk", "Windows 11-000002.vmdk", "Windows 11-000003.vmdk"])
        let survey = try folder.survey().survey
        #expect(survey.disk.file == "Windows 11-000003.vmdk" && survey.disk.snapshotsBelow == 3)
    }

    @Test func aFolderWithoutSettingsImportsTheTopOfASparseChain() throws {
        let folder = try ImportTestFolder()
        try sparseChain(folder, deltas: ["Windows 11-000001.vmdk", "Windows 11-000002.vmdk", "Windows 11-000003.vmdk"])
        let survey = try folder.survey().survey
        #expect(survey.layout == .disk && survey.disk.file == "Windows 11-000003.vmdk")
    }

    // A delta whose grain directory is damaged still names its parent, whose older state never stands in for it.
    @Test func aDamagedDeltaKeepsItsPlaceInTheChain() throws {
        let folder = try ImportTestFolder()
        try sparseChain(folder, deltas: ["Windows 11-000001.vmdk"])
        let delta = folder.root.appending(path: "Windows 11-000001.vmdk")
        var bytes = try Data(contentsOf: delta)
        let directory = Int(LittleEndian.read64([UInt8](bytes.prefix(512)), 56)) * 512
        ImportFixtures.put(&bytes, UInt32(0x00FF_FFFF), at: directory)
        try folder.write("Windows 11-000001.vmdk", bytes)
        #expect(try folder.refusal() == .malformed(.grainTable))
    }

    @Test func twoSparseDeltasOverOneBaseBranch() throws {
        let branched = try ImportTestFolder()
        try sparseChain(branched, deltas: ["Windows 11-000001.vmdk", "Windows 11-000002.vmdk"], branching: true)
        #expect(try branched.refusal() == .branchingSnapshots)
        try branched.write("Windows 11.vmx", ImportFixtures.vmx(encrypted: true))
        #expect(try branched.refusal() == .branchingSnapshots)
    }

    @Test func severalMachinesAndSeveralWindowsDisksAreRefused() throws {
        let machines = try ImportTestFolder()
        try machines.write("a.vmx", ImportFixtures.vmx())
        try machines.write("b.vmx", ImportFixtures.vmx())
        #expect(try machines.refusal() == .severalMachines)
    }

    @Test func x64WindowsIsRefusedAndADiskThatStartsNothingSaysSo() throws {
        let x64 = try ImportTestFolder()
        try x64.write("disk.vmdk", vmdk(SyntheticDisk.windowsDisk(machine: 0x8664), name: "disk.vmdk"))
        #expect(try x64.refusal() == .x86System(.windows))
        let empty = try ImportTestFolder()
        try empty.write("blank.img", Data(count: 4 << 20))
        #expect(try empty.refusal() == .nothingStarts(file: "blank.img"))
    }

    // MARK: - Linux (ADR-0147 points 1 and 2)

    @Test func linuxFromAVMDKFolderOnNVMe() throws {
        let folder = try ImportTestFolder()
        try folder.write(
            "Debian.vmx",
            ImportFixtures.vmx(
                name: "Debian", disks: [.init("nvme0:0", "Debian.vmdk")], tpm: false,
                generatedMACAddress: "00:0c:29:3e:4f:51"))
        try folder.write("Debian.vmdk", vmdk(Self.linux, name: "Debian.vmdk"))
        let found = try folder.survey()
        let survey = found.survey
        #expect(survey.system == .linux && survey.layout == .vmx && survey.suggestedName == "Debian")
        #expect(survey.disk.controller == .nvme && survey.preparationNotes.isEmpty)
        #expect(survey.systemUUID == nil, "a system UUID is Windows'")
        guard case .linux(let boot)? = survey.boot else {
            Issue.record("no Linux boot: \(String(describing: survey.boot))")
            return
        }
        #expect(boot.partition == 1 && boot.firstLBA == 64 && boot.description.hasPrefix("\\EFI\\BOOT\\BOOTAA64.EFI"))
        #expect(!survey.leftBehind.contains { if case .tpm = $0 { true } else { false } })
        #expect(survey.leftBehind.contains(.firmwareVariables))
        #expect(try found.disk.reader?.contents() == Self.linux)
    }

    @Test func linuxOnSATAGetsTheInitramfsNote() throws {
        let folder = try ImportTestFolder()
        try folder.write("Debian.vmx", ImportFixtures.vmx(disks: [.init("sata0:0", "Debian.vmdk")], tpm: false))
        try folder.write("Debian.vmdk", vmdk(Self.linux, name: "Debian.vmdk"))
        let survey = try folder.survey().survey
        #expect(survey.disk.controller == .sata && survey.preparationNotes == [.initramfs(.sata)])
        #expect(survey.preparationNotes[0].text.contains("dracut -f --regenerate-all --no-hostonly"))
    }

    @Test func linuxThatStartsOnlyFromABootEntryIsRefused() throws {
        let folder = try ImportTestFolder()
        try folder.write("debian.img", SyntheticDisk.linuxDisk(removable: false))
        #expect(try folder.refusal() == .linuxBootEntryOnly)
    }

    @Test func x86LinuxIsRefused() throws {
        let folder = try ImportTestFolder()
        try folder.write("debian.img", SyntheticDisk.linuxDisk(x86: true))
        #expect(try folder.refusal() == .x86System(.linux))
    }

    @Test func kernelFileBootIsRefused() throws {
        let folder = try ImportTestFolder()
        try folder.write("config.plist", ImportFixtures.applePlist(system: "Linux", kernel: "Data/vmlinuz"))
        try folder.write("Data/disk.img", Self.linux)
        #expect(try folder.refusal() == .unsupported(.kernelBoot))
    }

    @Test func linuxTakesItsSettingsMAC() throws {
        let vmx = try ImportTestFolder()
        try vmx.write(
            "Debian.vmx",
            ImportFixtures.vmx(
                disks: [.init("nvme0:0", "Debian.vmdk")], macAddress: "00:50:56:00:00:01",
                generatedMACAddress: "00:0c:29:3e:4f:51"))
        try vmx.write("Debian.vmdk", vmdk(Self.linux, name: "Debian.vmdk"))
        #expect(try vmx.survey().survey.macAddress == MACAddress("00:50:56:00:00:01"))
        let plist = try ImportTestFolder()
        try plist.write(
            "config.plist",
            ImportFixtures.machinePlist(
                drives: [.init("disk.qcow2", interface: "VirtIO")], macAddress: "52:54:00:12:34:56"))
        try plist.write("Data/disk.qcow2", SyntheticImages.qcow2(Self.linux))
        let survey = try plist.survey().survey
        #expect(survey.system == .linux && survey.macAddress == MACAddress("52:54:00:12:34:56"))
        #expect(survey.disk.controller == .virtio && survey.systemUUID == nil)
        let multicast = try ImportTestFolder()
        try multicast.write(
            "Debian.vmx",
            ImportFixtures.vmx(disks: [.init("nvme0:0", "Debian.vmdk")], macAddress: "01:00:5e:00:00:01"))
        try multicast.write("Debian.vmdk", vmdk(Self.linux, name: "Debian.vmdk"))
        #expect(try multicast.survey().survey.macAddress == nil)
    }

    // MARK: - macOS (ADR-0147 point 4)

    func vmBundle(_ folder: ImportTestFolder, disk: Data = mac) throws {
        try folder.write("HardwareModel", Data("model".utf8))
        try folder.write("MachineIdentifier", Data("identifier".utf8))
        try folder.write("AuxiliaryStorage", Data(count: 1 << 20))
        try folder.write("Disk.img", disk)
    }

    @Test func macOSFromAVMBundle() throws {
        let folder = try ImportTestFolder()
        try vmBundle(folder)
        try folder.write("RestoreImage.ipsw", Data(count: 512))
        let found = try folder.survey()
        let survey = found.survey
        #expect(survey.system == .macOS && survey.layout == .vmBundle && survey.disk.file == "Disk.img")
        #expect(survey.platformDigest?.count == 64 && survey.otherDisks.isEmpty)
        #expect(found.platform?.auxiliaryStorageName == "AuxiliaryStorage")
        guard case .macOS(let boot)? = survey.boot else {
            Issue.record("no macOS boot")
            return
        }
        #expect(boot.container == 2 && boot.hasRecovery && boot.firstLBA == 2112)
        #expect(!survey.leftBehind.contains(.firmwareVariables))
        #expect(survey.identityLine == ImportSurvey.macIdentityText(kept: true))
    }

    @Test func macOSFromAnAppleBackendPlist() throws {
        let folder = try ImportTestFolder()
        try folder.write("config.plist", ImportFixtures.applePlist(name: "Sonoma"))
        try folder.write("Data/disk.img", Self.mac)
        try folder.write("Data/AuxiliaryStorage", Data(count: 1 << 20))
        let found = try folder.survey()
        #expect(found.survey.system == .macOS && found.survey.layout == .machinePlist)
        #expect(
            found.survey.suggestedName == "Sonoma" && found.platform?.auxiliaryStorageName == "Data/AuxiliaryStorage")
        #expect(found.survey.cpuCount == 4 && found.survey.memorySize == 8 << 30)
    }

    @Test func aReadOnlyDriveIsNoDisk() throws {
        let folder = try ImportTestFolder()
        try folder.write(
            "config.plist",
            ImportFixtures.applePlist(
                system: "Linux", drives: [.init("installer.img", readOnly: true), .init("disk.img")]))
        try folder.write("Data/installer.img", Self.linux)
        try folder.write("Data/disk.img", Self.linux)
        let survey = try folder.survey().survey
        #expect(survey.disk.file == "Data/disk.img" && survey.otherDisks.isEmpty)
    }

    @Test func anExternalDriveStaysBehind() throws {
        let folder = try ImportTestFolder()
        try folder.write(
            "config.plist",
            ImportFixtures.applePlist(system: "Linux", drives: [.init("disk.img", nvme: true), .init(nil)]))
        try folder.write("Data/disk.img", Self.linux)
        let survey = try folder.survey().survey
        #expect(survey.disk.file == "Data/disk.img" && survey.disk.controller == .nvme && survey.otherDisks.isEmpty)
    }

    @Test func aMacOSDiskWithoutItsFilesIsRefused() throws {
        let folder = try ImportTestFolder()
        try folder.write("Disk.img", Self.mac)
        #expect(try folder.refusal() == .macOSFilesMissing)
        let plist = try ImportTestFolder()
        try plist.write("config.plist", ImportFixtures.applePlist(hardwareModel: nil))
        try plist.write("Data/disk.img", Self.mac)
        try plist.write("Data/AuxiliaryStorage", Data(count: 1 << 20))
        #expect(try plist.refusal() == .macOSFilesMissing)
    }

    @Test func platformFilesOutsideTheirBoundsAreMalformed() throws {
        let folder = try ImportTestFolder()
        try vmBundle(folder)
        try folder.write("AuxiliaryStorage", Data())
        #expect(try folder.refusal() == .malformed(.auxiliaryStorage))
        try folder.write("AuxiliaryStorage", Data(count: 1 << 20))
        try folder.write("HardwareModel", Data(count: (64 << 10) + 1))
        #expect(try folder.refusal() == .malformed(.macPlatform))
    }

    // MARK: - Every system (ADR-0147 point 6)

    // A layer beside a RAW disk holds its current state as much as one beside an ASIF disk: the base is stale.
    @Test func aRawDiskWithLayersBesideItIsRefused() throws {
        let folder = try ImportTestFolder()
        try folder.write("config.plist", ImportFixtures.applePlist(system: "Linux"))
        try folder.write("Data/disk.img", Self.linux)
        try folder.write("Data/disk.img.current.asif", Self.asif)
        #expect(try folder.refusal() == .unsupported(.layeredImage))
    }

    // An other disk's layers hold its current state too, so the import is refused, not the disk left behind.
    @Test func anOtherDiskWithLayersIsRefused() throws {
        let folder = try ImportTestFolder()
        try folder.write(
            "config.plist",
            ImportFixtures.applePlist(system: "Linux", drives: [.init("disk.img"), .init("data.img")]))
        try folder.write("Data/disk.img", Self.linux)
        try folder.write("Data/data.img", Data(count: 1 << 20))
        #expect(try folder.survey().survey.otherDisks.map(\.file) == ["Data/data.img"])
        try folder.write("Data/data.img.current.asif", Self.asif)
        #expect(try folder.refusal() == .unsupported(.layeredImage))
    }

    @Test func anASIFDiskTakesItsSystemFromItsSettings() throws {
        let folder = try ImportTestFolder()
        try folder.write("config.plist", ImportFixtures.applePlist(system: "Linux", drives: [.init("disk.asif")]))
        try folder.write("Data/disk.asif", Self.asif)
        let found = try folder.survey()
        let survey = found.survey
        #expect(survey.system == .linux && survey.disk.format == .asif && survey.disk.virtualSize == nil)
        #expect(survey.boot == nil && survey.disk.estimate == UInt64(Self.asif.count))
        #expect(try survey.checked() == survey)
        guard case .asif = found.disk else {
            Issue.record("not an ASIF source")
            return
        }
        let bundle = try ImportTestFolder()
        try vmBundle(bundle, disk: Self.asif)
        #expect(try bundle.survey().survey.system == .macOS)
    }

    @Test func aLoneASIFIsRefused() throws {
        let folder = try ImportTestFolder()
        try folder.write("disk.asif", Self.asif)
        #expect(try folder.refusal() == .unsupported(.asifAlone))
        #expect(try folder.refusal(chosen: "disk.asif") == .unsupported(.asifAlone))
    }

    @Test func anEncryptedASIFIsEncryptedBeforeAnyCopy() throws {
        let folder = try ImportTestFolder()
        try folder.write("config.plist", ImportFixtures.applePlist(system: "Linux", drives: [.init("disk.asif")]))
        try folder.write("Data/disk.asif", Data("encrcdsa".utf8) + Data(count: 4096))
        #expect(try folder.refusal() == .encrypted)
    }

    @Test func aSaveFileIsSuspended() throws {
        let folder = try ImportTestFolder()
        try vmBundle(folder)
        try folder.write("SaveFile.vzvmsave", Data(count: 512))
        #expect(try folder.refusal() == .suspended)
    }

    @Test func vmstateIsSuspendedInAnAppleBundle() throws {
        let folder = try ImportTestFolder()
        try folder.write("config.plist", ImportFixtures.applePlist(system: "Linux"))
        try folder.write("Data/disk.img", Self.linux)
        try folder.write("Data/vmstate", Data(count: 512))
        #expect(try folder.refusal() == .suspended)
    }

    // Virtualization.framework holds a running machine's disk with an exclusive lock, which another open sees.
    @Test func aLockedDiskIsStillOpen() throws {
        let folder = try ImportTestFolder()
        try folder.write("disk.img", Self.linux)
        let holder = open(folder.root.appending(path: "disk.img").path, O_RDONLY)
        try #require(holder >= 0)
        defer { close(holder) }
        try #require(flock(holder, LOCK_EX | LOCK_NB) == 0)
        #expect(try folder.refusal() == .stillOpen(file: "disk.img"))
        flock(holder, LOCK_UN)
        #expect(try folder.refusal() == nil)
    }

    // A process's fcntl locks never conflict with its own, so another process holds QEMU's kind of lock.
    @Test func anotherProcesssReadLockOnAByteIsStillOpen() throws {
        let folder = try ImportTestFolder()
        try folder.write("disk.img", Self.linux)
        let holder = Process()
        holder.executableURL = Bundle(for: ProbeLocator.self).bundleURL.deletingLastPathComponent()
            .appending(path: "OSMatesUnpackerProbe")
        holder.arguments = ["--hold-read-lock", folder.root.appending(path: "disk.img").path, "100"]
        let input = Pipe()
        let output = Pipe()
        holder.standardInput = input
        holder.standardOutput = output
        try holder.run()
        defer { holder.terminate() }
        let said = output.fileHandleForReading.availableData
        try #require(String(decoding: said, as: UTF8.self) == "held\n")
        #expect(try folder.refusal() == .stillOpen(file: "disk.img"))
        try input.fileHandleForWriting.close()
        holder.waitUntilExit()
        #expect(holder.terminationStatus == EXIT_SUCCESS)
        #expect(try folder.refusal() == nil)
    }

    // An open file description's lock is owned by that open, so this process's ask meets it as another's.
    @Test func anOpenFileDescriptionsReadLockIsStillOpen() throws {
        let folder = try ImportTestFolder()
        try folder.write("disk.img", Self.linux)
        let holder = open(folder.root.appending(path: "disk.img").path, O_RDONLY)
        try #require(holder >= 0)
        var lock = Darwin.flock()
        lock.l_type = Int16(F_RDLCK)
        lock.l_whence = Int16(SEEK_SET)
        lock.l_start = 100
        lock.l_len = 1
        try #require(fcntl(holder, F_OFD_SETLK, &lock) == 0)
        #expect(try folder.refusal() == .stillOpen(file: "disk.img"))
        close(holder)
        #expect(try folder.refusal() == nil)
    }

    // The walk lists a saved state folders down, where an app may keep it (ADR-0147 point 6).
    @Test func aSavedStateFoldersDownIsSuspended() throws {
        let folder = try ImportTestFolder()
        try folder.write("disk.img", Self.linux)
        try folder.write("States/2026-12-08/Saved/State.vzvmsave", Data(count: 512))
        #expect(try folder.refusal() == nil, "the test folder's own listing stops at depth 2")
        #expect(try folder.walkedRefusal() == .suspended)
    }

    // MARK: - Other disks (ADR-0147 point 7)

    @Test func otherDisksComeInSettingsOrder() throws {
        let folder = try ImportTestFolder()
        try folder.write(
            "Debian.vmx",
            ImportFixtures.vmx(
                disks: [
                    .init("sata0:0", "second.vmdk"), .init("nvme0:1", "first.vmdk"), .init("nvme0:0", "Debian.vmdk"),
                ]))
        try folder.write("Debian.vmdk", vmdk(Self.linux, name: "Debian.vmdk"))
        try folder.write("first.vmdk", vmdk(Data(count: 1 << 20), name: "first.vmdk"))
        try folder.write("second.vmdk", vmdk(Data(count: 2 << 20), name: "second.vmdk"))
        try folder.write("stray.vmdk", vmdk(Data(count: 1 << 20), name: "stray.vmdk"))
        let found = try folder.survey()
        #expect(found.survey.disk.file == "Debian.vmdk")
        #expect(found.survey.otherDisks.map(\.file) == ["first.vmdk", "second.vmdk"])
        #expect(found.survey.otherDisks.map(\.virtualSize) == [1 << 20, 2 << 20])
        #expect(found.others.count == 2)
    }

    @Test func aSecondSystemDiskInTheSettingsComesAlong() throws {
        let folder = try ImportTestFolder()
        try folder.write(
            "Windows 11.vmx",
            ImportFixtures.vmx(disks: [.init("nvme0:0", "Windows 11.vmdk"), .init("nvme0:1", "other.vmdk")]))
        try folder.write("Windows 11.vmdk", vmdk(name: "Windows 11.vmdk"))
        try folder.write("other.vmdk", vmdk(name: "other.vmdk"))
        let survey = try folder.survey().survey
        #expect(survey.disk.file == "Windows 11.vmdk" && survey.otherDisks.map(\.file) == ["other.vmdk"])
    }

    // An old clone kept as a second disk starts a system too, but it is not the machine.
    @Test func aSecondSystemDiskNeverStandsInForAFirstOneNotRead() throws {
        let folder = try ImportTestFolder()
        try folder.write(
            "Windows 11.vmx",
            ImportFixtures.vmx(disks: [.init("nvme0:0", "Windows 11.vmdk"), .init("nvme0:1", "old.vmdk")]))
        try folder.write("old.vmdk", vmdk(name: "old.vmdk"))
        #expect(try folder.refusal() == .missingFile("Windows 11.vmdk"))
        var open = ImportFixtures.SparseOptions()
        open.uncleanShutdown = true
        try folder.write("Windows 11.vmdk", vmdk(name: "Windows 11.vmdk", open))
        #expect(try folder.refusal() == .stillOpen(file: "Windows 11.vmdk"))
        let bundle = try ImportTestFolder()
        try bundle.write(
            "config.plist", ImportFixtures.machinePlist(drives: [.init("disk.qcow2"), .init("old.img")]))
        try bundle.write("Data/disk.qcow2", SyntheticImages.qcow2(Self.windows).prefix(100))
        try bundle.write("Data/old.img", Self.windows)
        #expect(try bundle.refusal() == .malformed(.qcow2Image))
    }

    // A disk that starts nothing is a data disk, whatever its place.
    @Test func aDataDiskFirstInTheSettingsLeavesTheMachineToTheNext() throws {
        let folder = try ImportTestFolder()
        try folder.write(
            "Windows 11.vmx",
            ImportFixtures.vmx(disks: [.init("nvme0:0", "data.vmdk"), .init("nvme0:1", "Windows 11.vmdk")]))
        try folder.write("data.vmdk", vmdk(Data(count: 1 << 20), name: "data.vmdk"))
        try folder.write("Windows 11.vmdk", vmdk(name: "Windows 11.vmdk"))
        let survey = try folder.survey().survey
        #expect(survey.disk.file == "Windows 11.vmdk" && survey.otherDisks.map(\.file) == ["data.vmdk"])
    }

    @Test func anotherDiskThatIsGoneIsCounted() throws {
        let folder = try ImportTestFolder()
        try folder.write(
            "Debian.vmx",
            ImportFixtures.vmx(disks: [.init("nvme0:0", "Debian.vmdk"), .init("nvme0:1", "gone.vmdk")]))
        try folder.write("Debian.vmdk", vmdk(Self.linux, name: "Debian.vmdk"))
        let survey = try folder.survey().survey
        #expect(
            survey.otherDisks.isEmpty
                && survey.leftBehind.contains(
                    .otherDisks(OtherDisksBehind([], notInFolder: 1)))
        )
    }

    // A machine can keep a disk on another drive: the first is what it starts from, and a later one is counted.
    @Test(arguments: ["/Volumes/Elsewhere/data.vmdk", "../Elsewhere/data.vmdk"])
    func aDiskOutsideTheFolderIsNeverDroppedInSilence(path: String) throws {
        let folder = try ImportTestFolder()
        try folder.write(
            "Debian.vmx",
            ImportFixtures.vmx(
                disks: [.init("nvme0:0", "Debian.vmdk"), .init("nvme0:1", path), .init("nvme0:2", "last.vmdk")]))
        try folder.write("Debian.vmdk", vmdk(Self.linux, name: "Debian.vmdk"))
        try folder.write("last.vmdk", vmdk(Data(count: 1 << 20), name: "last.vmdk"))
        let survey = try folder.survey().survey
        #expect(survey.disk.file == "Debian.vmdk" && survey.otherDisks.map(\.file) == ["last.vmdk"])
        #expect(survey.leftBehind.contains(.otherDisks(OtherDisksBehind([], notInFolder: 1))))
        try folder.write(
            "Debian.vmx", ImportFixtures.vmx(disks: [.init("nvme0:0", path), .init("nvme0:1", "Debian.vmdk")]))
        #expect(try folder.refusal() == .outsideFolder(file: "data.vmdk"))
    }

    @Test func aDriveKeptAsABookmarkIsCounted() throws {
        let folder = try ImportTestFolder()
        func write(_ drive: ImportFixtures.AppleDrive) throws -> ImportSurvey {
            try folder.write(
                "config.plist", ImportFixtures.applePlist(system: "Linux", drives: [.init("disk.img"), drive]))
            return try folder.survey().survey
        }
        try folder.write("Data/disk.img", Self.linux)
        let counted = LeftBehind.otherDisks(OtherDisksBehind([], notInFolder: 1))
        #expect(try write(.init(nil, bookmark: Data("book".utf8))).leftBehind.contains(counted))
        // Installer media, and a drive that may be empty.
        #expect(try !write(.init(nil, readOnly: true, bookmark: Data("book".utf8))).leftBehind.contains(counted))
        #expect(try !write(.init(nil)).leftBehind.contains(counted))
    }

    // An encrypted disk can be fixed in its app, a split one too, and a damaged one can't: each says which it is.
    @Test func otherDisksStayBehindWithTheirReasons() throws {
        let folder = try ImportTestFolder()
        try hdd(folder)
        let unread: [(String, encryption: String?, storages: Int)] = [
            ("a.hdd", "{AAAAAAAA-0000-0000-0000-000000000001}", 1), ("b.hdd", nil, 2),
        ]
        for (name, encryption, storages) in unread {
            try folder.write(
                "\(name)/DiskDescriptor.xml",
                ImportFixtures.diskDescriptor(
                    sectors: 2048, images: [.init(guid: ImportFixtures.topGUID, file: "disk.hds")],
                    encryption: encryption, storages: storages))
        }
        let survey = try folder.survey().survey
        let names = ["a.hdd/DiskDescriptor.xml", "b.hdd/DiskDescriptor.xml"]
        #expect(survey.disk.file == "Windows.hdd/DiskDescriptor.xml" && survey.otherDisks.isEmpty)
        #expect(
            survey.leftBehind.contains(
                .otherDisks(
                    OtherDisksBehind(
                        names, problems: [names[0]: .encrypted, names[1]: .unsupported(.splitStorage)]))))
        #expect(try survey.checked() == survey)
    }

    @Test func disksPastFifteenStayBehind() throws {
        let folder = try ImportTestFolder()
        try folder.write("Disk.img", Self.linux)
        let names = (1...16).map { String(format: "data-%02d.img", $0) }
        for name in names {
            try folder.write(name, Data(count: 1 << 20))
        }
        let survey = try folder.survey().survey
        #expect(survey.system == .linux && survey.disk.file == "Disk.img")
        #expect(survey.otherDisks.count == ImportSurvey.mostOtherDisks)
        #expect(survey.leftBehind.contains(.otherDisks(OtherDisksBehind([names[15]]))))
    }

    @Test func aChosenDiskBringsNoOtherDisk() throws {
        let folder = try ImportTestFolder()
        try folder.write("Disk.img", Self.linux)
        try folder.write("data.img", Data(count: 1 << 20))
        #expect(try folder.survey().survey.otherDisks.map(\.file) == ["data.img"])
        let chosen = try folder.survey(chosen: "Disk.img").survey
        #expect(
            chosen.otherDisks.isEmpty
                && !chosen.leftBehind.contains { if case .otherDisks = $0 { true } else { false } })
    }

    @Test func twoLooseSystemDisksAreRefused() throws {
        let folder = try ImportTestFolder()
        try folder.write("a.img", Self.linux)
        try folder.write("b.img", Self.windows)
        #expect(try folder.refusal() == .severalSystemDisks)
    }

    @Test func bitLockerComesFromItsSectorOnly() throws {
        let folder = try ImportTestFolder()
        try folder.write("disk.img", Self.plainWindows)
        let survey = try folder.survey().survey
        #expect(!survey.bitLocker && survey.disk.format == .raw && !survey.disk.sparseOnly)
    }

    @Test func listsWhatStaysBehind() throws {
        let folder = try ImportTestFolder()
        try folder.write(
            "Windows 11.vmx",
            ImportFixtures.vmx(disks: [.init("nvme0:0", "Windows 11.vmdk"), .init("nvme0:1", "data.vmdk")]))
        try folder.write("Windows 11.vmdk", vmdk(name: "Windows 11.vmdk"))
        try folder.write("data.vmdk", vmdk(Data(count: 1 << 20), name: "data.vmdk"))
        try folder.write("Windows 11-Snapshot1.vmsn", Data(count: 512))
        let survey = try folder.survey().survey
        #expect(survey.otherDisks.map(\.file) == ["data.vmdk"])
        #expect(survey.leftBehind.contains(.savedStates(1)) && survey.savedStates == 1)
        #expect(survey.leftBehindLines.contains { $0.contains("BitLocker") })
    }

    @Test func theEstimateIsWhatTheSourceHolds() throws {
        let sparse = try ImportTestFolder()
        try sparse.write("disk.vmdk", vmdk(name: "disk.vmdk"))
        let survey = try sparse.survey().survey
        #expect(
            survey.disk.sparseOnly && survey.disk.estimate > 0 && survey.disk.estimate < survey.disk.virtualSize ?? 0)
        let flat = try ImportTestFolder()
        let (descriptor, data) = ImportFixtures.flatVMDK(Self.windows, flatName: "disk-flat.vmdk")
        try flat.write("disk.vmdk", descriptor)
        try flat.write("disk-flat.vmdk", data)
        #expect(try !flat.survey(chosen: "disk.vmdk").survey.disk.sparseOnly)
    }
}
