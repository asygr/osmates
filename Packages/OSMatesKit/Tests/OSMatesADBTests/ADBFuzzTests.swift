import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Testing

@testable import OSMatesADB

// The host's side of adb against what a guest's adbd sends, and the screen its uiautomator writes (ADR-0103).
enum ADBFuzzTargets {
    static let all: [FuzzTarget] = [ADBMessagesFuzz.target, ADBAnswersFuzz.target, UIDumpFuzz.target]
    static let names = all.map(\.name)

    static func named(_ name: String) -> FuzzTarget {
        guard let target = all.first(where: { $0.name == name }) else { fatalError("no fuzz target named \(name)") }
        return target
    }
}

// Each target in a child of its own, at most OSMATES_FUZZ_JOBS at once; `make test` runs it after the unit tests.
@Suite struct ADBFuzzTests {
    @Test(
        .timeLimit(.minutes(FuzzCampaign.timeLimitMinutes(of: ADBFuzzTargets.names))),
        arguments: ADBFuzzTargets.names)
    func survives(_ name: String) async throws {
        guard let campaign = try FuzzCampaign.make(for: ADBFuzzTargets.named(name)) else { return }
        let survived = await FuzzCampaign.slots.run {
            await #expect(processExitsWith: .success) { [campaign = campaign as FuzzCampaign] in
                FuzzRunner.run(ADBFuzzTargets.named(campaign.target), campaign)
            } != nil
        }
        guard survived else {
            let finding = try FuzzRunner.finding(of: campaign)
            Attachment.record(finding.input, named: "\(name)-\(finding.kind.rawValue).bin")
            Attachment.record(finding.standardError, named: "\(name)-stderr.txt")
            Issue.record(Comment(rawValue: finding.issue))
            return
        }
        if campaign.seconds != nil {
            for line in FuzzRunner.summary(of: campaign) { print(line) }
        }
        FuzzRunner.removeWork(of: campaign)
    }

    @Test(.enabled(if: FuzzCampaign.replay != nil)) func replays() throws {
        guard let (name, file) = FuzzCampaign.replay, ADBFuzzTargets.names.contains(name) else { return }
        try FuzzRunner.replay(ADBFuzzTargets.named(name), file: file)
    }

    @Test(.enabled(if: FuzzCampaign.writesSeeds)) func writesSeeds() throws {
        for target in ADBFuzzTargets.all {
            try FuzzCorpus.write(target.seeds, of: target.name)
        }
    }

    @Test func everyTargetHasACorpus() throws {
        for name in ADBFuzzTargets.names {
            #expect(try !FuzzCorpus.inputs(of: name).isEmpty, "\(name)")
        }
    }

    @Test func everyCorpusHasATarget() throws {
        #expect(FuzzCorpus.suites["ADBFuzzTests"] == ADBFuzzTargets.names)
        #expect(try FuzzCorpus.orphans() == [])
    }
}

// adbd's bytes in pieces the first byte sizes, taken by one stream that is never read and by the shell protocol:
// nothing kept passes its bound, and each message writes back as itself.
enum ADBMessagesFuzz {
    static let target = FuzzTarget(
        name: "adb-messages", maximumSize: 1 << 16,
        words: [0, 1, 4, 24, 0x0100_0001, 1 << 18, 1 << 20, 0x7FFF_FFFF, 0xFFFF_FFFF],
        tokens: ["CNXN", "AUTH", "OPEN", "OKAY", "CLSE", "WRTE", "STLS"].map { Array($0.utf8) }, seeds: seeds
    ) { bytes in
        guard let size = bytes.first else { return }
        let rest = Array(bytes.dropFirst())
        let piece = max(1, Int(size))
        var reader = ADBPacketReader()
        var streams = [true, false].map(ADBStream.State.init(delaysAcks:))
        var shell = ADBShellReader()
        for start in stride(from: 0, to: rest.count, by: piece) {
            reader.append(Data(rest[start..<min(start + piece, rest.count)]))
            do {
                while let packet = try reader.next() {
                    guard packet.payload.count <= ADBPacketReader.maximumPayload else {
                        fatalError("adb-messages: a payload past the bound")
                    }
                    var again = ADBPacketReader()
                    again.append(packet.encoded)
                    guard try again.next() == packet else {
                        fatalError("adb-messages: a message that does not write back as itself")
                    }
                    for index in streams.indices {
                        if packet.command == .okay { try? streams[index].acknowledge(packet) }
                        if packet.command == .write { try? streams[index].take(packet) }
                        guard streams[index].received.count <= ADBConnection.window + ADBPacketReader.maximumPayload,
                            (0...Int(Int32.max)).contains(streams[index].credit)
                        else { fatalError("adb-messages: a stream past its window") }
                    }
                    guard packet.command == .write else { continue }
                    let kept = try shell.read(packet.payload).reduce(0) { count, event in
                        switch event {
                        case .output(let part), .error(let part): count + part.count
                        case .exit: count + 1
                        }
                    }
                    guard kept <= packet.payload.count else { fatalError("adb-messages: output out of nothing") }
                }
            } catch {
                return
            }
            guard reader.waiting < ADBPacket.headerSize + ADBPacketReader.maximumPayload else {
                fatalError("adb-messages: more waits than a message")
            }
        }
    }

    static func packet(_ command: ADBPacket.Command, _ first: UInt32, _ second: UInt32, _ payload: [UInt8] = [])
        -> [UInt8]
    {
        Array(ADBPacket(command: command, first: first, second: second, payload: Data(payload)).encoded)
    }

    static let greeting = packet(.connect, 0x0100_0001, 1 << 20, Array("device::features=shell_v2,delayed_ack".utf8))

    static let seeds: [FuzzSeed] = [
        FuzzSeed("greeting", [64] + greeting),
        FuzzSeed("auth", [24] + packet(.authenticate, 1, 0, Array(repeating: 7, count: 20))),
        FuzzSeed(
            "program",
            [200] + greeting + packet(.okay, 9, 1, [0, 0, 0, 2])
                + packet(.write, 9, 1, [1, 2, 0, 0, 0, 0x34, 0x0A, 2, 1, 0, 0, 0, 0x65, 3, 1, 0, 0, 0, 0])
                + packet(.close, 9, 1)),
        FuzzSeed("in-parts", [3] + packet(.okay, 9, 1) + packet(.write, 9, 1, [1, 4, 0, 0, 0, 1])),
        FuzzSeed("cut", [16] + Array(greeting.prefix(30))),
        FuzzSeed(
            "too-large",
            [24] + Array(packet(.write, 9, 1).prefix(12)) + [1, 0, 4, 0, 0, 0, 0, 0, 0xA8, 0xAD, 0xAB, 0xBA]),
    ]
}

// What adbd and Android's programs answer, by the first byte: whatever is taken holds the port's bounds.
enum ADBAnswersFuzz {
    static let target = FuzzTarget(
        name: "adb-answers", maximumSize: 1 << 16,
        words: [0, 2, 40, 4096, 0x0100_0001, 0x8000_0000, 0xFFFF_FFFF],
        tokens: [
            "STA2", "LST2", "STAT", "device::features=", "shell_v2", "delayed_ack", " inet ", " inet6 ", "/24", " 0A ",
            "0100007F:1F90", "\n", "Physical size: ", "mCurrentRotation=ROTATION_",
            " connected", "PING ", "nc: Timeout",
        ].map { Array($0.utf8) }, seeds: seeds
    ) { bytes in
        guard let kind = bytes.first else { return }
        let rest = Data(bytes.dropFirst())
        switch kind % 10 {
        case 0:
            for (id, size) in [("STA2", 72), ("LST2", 72), ("STAT", 16)] where rest.count >= size {
                _ = try? ADBSync.stat(from: Data(rest.prefix(size)), as: id)
            }
        case 1:
            guard rest.count >= 8 else { return }
            let packet = ADBPacket(
                command: .connect, first: rest.littleEndian(UInt32.self, at: 0),
                second: rest.littleEndian(UInt32.self, at: 4), payload: Data(rest.dropFirst(8)))
            guard let banner = try? ADBConnection.banner(of: packet) else { return }
            guard (4096...ADBPacketReader.maximumPayload).contains(banner.maximumPayload) else {
                fatalError("adb-answers: a largest message past the bound")
            }
        case 2:
            guard let identity = try? AndroidAnswers.identity(rest) else { return }
            guard (try? identity.validate()) != nil else { fatalError("adb-answers: an identity that isn't one") }
        case 3:
            guard let info = try? AndroidAnswers.info(rest) else { return }
            guard info.hostname.utf8.count <= GuestInfo.maximumField, info.kernel.utf8.count <= GuestInfo.maximumField,
                info.addresses.count <= GuestInfo.maximumAddresses
            else { fatalError("adb-answers: details past their bounds") }
        case 4: _ = try? AndroidAnswers.digest(rest)
        case 7:
            guard let panel = try? AndroidAnswers.panel(rest) else { return }
            guard panel.width > 0, panel.height > 0 else { fatalError("adb-answers: a display without sides") }
        case 8: _ = try? AndroidAnswers.screenTurn(rest)
        case 9:
            let targets = ["8.8.8.8:53", "1.1.1.1:53"]
            let check = AndroidAnswers.networkCheck(rest, targets: targets, lookup: true)
            guard check.probes.map(\.target) == targets, check.lookups.count == 1,
                check.probes.allSatisfy({ ($0.error ?? "").utf8.count <= GuestInfo.maximumField })
            else { fatalError("adb-answers: a network check past its bounds") }
        case 5:
            guard AndroidAnswers.listeningPorts(rest).ports.count <= ListeningPorts.maximumListeners else {
                fatalError("adb-answers: more ports than the bound")
            }
        default:
            var head = rest
            guard let pid = try? AndroidProcess.startedProcess(&head) else { return }
            guard pid > 1, head.count < rest.count else { fatalError("adb-answers: a process id out of nothing") }
        }
    }

    static let seeds: [FuzzSeed] = [
        FuzzSeed("status", [0] + Array("STA2".utf8) + [UInt8](repeating: 1, count: 68)),
        FuzzSeed("status-1", [0] + Array("STAT".utf8) + [0xA4, 0x81, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0]),
        FuzzSeed("banner", [1, 1, 0, 0, 1, 0, 0, 16, 0] + Array("device::features=shell_v2,delayed_ack".utf8)),
        FuzzSeed("panel", [7] + Array("Physical size: 1080x2400\n".utf8)),
        FuzzSeed("turn", [8] + Array("mCurrentRotation=ROTATION_90\n".utf8)),
        FuzzSeed(
            "network",
            [9]
                + Array("1 nc: connect: Connection refused\n0 connected\nPING a.root-servers.net (198.41.0.4)\n".utf8)),
        FuzzSeed("identity", [2] + Array("17\ngeneric/a/b:17/c/1:userdebug/test-keys\naarch64\n".utf8)),
        FuzzSeed(
            "info",
            [3]
                + Array(
                    "localhost\n17\n6.18.32\n1798424184.5\n2: eth0    inet 10.0.2.15/24 brd 10.0.2.255\n".utf8)),
        FuzzSeed("digest", [4] + Array("12\n\(String(repeating: "a", count: 64))  -\n".utf8)),
        FuzzSeed(
            "ports",
            [5]
                + Array(
                    """
                      sl  local_address rem_address   st
                       0: 0100007F:1F90 00000000:0000 0A 0:0 0:0 0 10123 0 1
                       1: 0000000000000000FFFF00000F02000A:1F91 0:0 0A 0:0 00:0 0 10001 0 1

                    """.utf8)),
        FuzzSeed("process", [6] + Array("4242\nout".utf8)),
    ]
}

// A dump as a guest may write it: what comes out lists as a tree the port takes.
enum UIDumpFuzz {
    static let target = FuzzTarget(
        name: "ui-dump", maximumSize: 1 << 16,
        tokens: [
            "<node ", "</node>", "<window ", "<display id=\"0\">", "<hierarchy rotation=\"1\">",
            "bounds=\"[0,0][9,9]\"",
            "class=\"EditText\"", "text=\"", "<!", "&#10;", "]]>",
        ].map { Array($0.utf8) }, seeds: seeds
    ) { bytes in
        guard let dump = try? UIDump(Data(bytes)) else { return }
        guard dump.nodes.count <= UIDump.maximumNodes else { fatalError("ui-dump: more nodes than the bound") }
        for request in [
            AccessibilityTreeRequest(scope: .screen, includesOffscreen: true),
            AccessibilityTreeRequest(scope: .screen, maximumDepth: 2, maximumElements: 5),
        ] {
            var refs = ElementRefs()
            let roots = dump.nodes.indices.filter { dump.nodes[$0].depth == 0 }
            let tree = AndroidGuest.tree(
                dump, from: roots, scope: .screen, request: request, display: (720, 1280),
                hasPlaces: true
            ) { refs.ref(for: $0, epoch: 1) }
            do {
                try tree.validate(against: request)
            } catch {
                fatalError("ui-dump: \(error)")
            }
        }
    }

    static let seeds: [FuzzSeed] = [
        FuzzSeed("windows", Array(AndroidElementsTests.screen().utf8)),
        FuzzSeed("turned", Array(AndroidElementsTests.screen(rotation: 1).utf8)),
        FuzzSeed("one-window", Array("<hierarchy rotation=\"0\"><node bounds=\"[0,0][9,9]\"/></hierarchy>".utf8)),
        FuzzSeed("entity", Array("<!DOCTYPE a [<!ENTITY x \"y\">]><a>&x;</a>".utf8)),
        FuzzSeed("cut", Array("<hierarchy><node text=\"a".utf8)),
    ]
}
