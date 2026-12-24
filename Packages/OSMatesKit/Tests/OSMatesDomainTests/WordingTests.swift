import Foundation
import OSMatesTesting
import Testing

@testable import OSMatesDomain

// ADR-0275: a cause crosses processes, and each reader words it.
@Suite(.timeLimit(.minutes(1))) struct WordingTests {
    @Test func aCauseIsWordedByTheReader() throws {
        let words = try ReaderWording.vietnamese([
            "%@ is ready": "%@ đã sẵn sàng",
            "The snapshot could not be taken: %@": "Không chụp được ảnh chụp nhanh: %@",
            "%@ did not stop.": "%@ không dừng.",
        ])
        let error = ServiceError.snapshotFailed(.machine(.didNotStop("dev")))
        let sent = try JSONDecoder().decode(Explanation.self, from: JSONEncoder().encode(Explanation(error)))
        #expect(sent.description == "The snapshot could not be taken: dev did not stop.")
        #expect(sent.explanation(in: words).description == "Không chụp được ảnh chụp nhanh: dev không dừng.")
        #expect(sent.explanation(in: words).code == sent.code && sent.explanation(in: words).kind == sent.kind)

        let notice = Notice(
            id: .ready(VirtualMachineID()), sequence: 1,
            subject: .ready(machine: VirtualMachineID(), name: "dev", kind: .downloaded))
        #expect(notice.title(in: words) == "dev đã sẵn sàng" && notice.title == "dev is ready")
    }

    // A translation may move the guest's words; they stay the guest's (ADR-0102).
    @Test func theGuestsWordsKeepTheirMark() throws {
        let words = try ReaderWording.vietnamese(["%@ said %@": "%2$@, theo %1$@"])
        let name = "dev"
        let guest = "*bold* _x_ `y` [a](b)\u{202E}"
        #expect(
            words.text("\(name) said \(words.guest(guest))").pieces
                == [.host("\u{2068}"), .guest(guest), .host("\u{2069}, theo \u{2068}dev\u{2069}")],
            "a person's sentence keeps its order around right-to-left words")
        #expect(
            Wording.english.text("\(name) said \(words.guest(guest))").pieces == [.host("dev said "), .guest(guest)])
    }

    // A program or an agent that looks for a name finds it.
    @Test func anEnglishSentenceKeepsANameAsItIs() {
        #expect(Wording.english("\("خادم") did not stop.") == "خادم did not stop.")
    }

    @Test func aDiskBeingConvertedHasOneUnit() {
        let phase = CreationStep.convertingDisk(written: 1_260_000_000, total: 34_400_000_000)
        #expect(phase.description == "Converting the disk, 1.3 of 34.4 GB")
        #expect(
            phase.description(in: Wording(bundle: .main, locale: Locale(identifier: "vi_VN")))
                == "Converting the disk, 1,3 of 34,4 GB")
    }

    // A sentence is text, not Markdown: names and commands in it come as they are.
    @Test func aSentenceIsNoMarkdown() {
        let name = "my_vm_1 *x* `y` <z> [a](b)"
        #expect(
            Wording.english("\(name) runs *now*, not _later_: `ls` a < b")
                == "\(name) runs *now*, not _later_: `ls` a < b")
        #expect(Wording.english("one\ntwo\n\n- three") == "one\ntwo\n\n- three")
    }

    // Every sample of every case crosses with its cause.
    @Test(arguments: ServiceErrorSamples.all) func everyServiceErrorKeepsItsCause(_ error: ServiceError) throws {
        let explanation = Explanation(error)
        #expect(explanation.cause == .service(error))
        let sent = try JSONDecoder().decode(Explanation.self, from: JSONEncoder().encode(explanation))
        #expect(sent == explanation)
        #expect(sent.explanation(in: .english) == explanation)
    }

    // An explanation kept before causes came still opens (ADR-0275 point 9).
    @Test func anExplanationWithoutACauseIsShownAsItCame() throws {
        var old = Explanation(ServiceError.noSuchMachine("dev"))
        old.cause = nil
        let data = try JSONEncoder().encode(old)
        #expect(!String(decoding: data, as: UTF8.self).contains("cause"))
        let read = try JSONDecoder().decode(Explanation.self, from: data)
        #expect(read == old && read.explanation(in: .english) == old)
    }

    // A creation or a machine outlives the build that wrote it: a cause this build doesn't know leaves the English
    // (ADR-0275 point 9).
    @Test func aCauseThisBuildDoesNotKnowIsRead() throws {
        let explanation = Explanation(ServiceError.noSuchMachine("dev"))
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(explanation))
        var saved = try #require(object as? [String: Any])
        saved["cause"] = ["aLaterCause": ["_0": "dev"]]
        let read = try JSONDecoder().decode(Explanation.self, from: JSONSerialization.data(withJSONObject: saved))
        #expect(read.cause == nil)
        #expect(read.explanation(in: .english).description == explanation.description)
    }

    @Test func aStatedReasonKeepsItsCauseAndOpensPlainEnglish() throws {
        struct Holder: Codable, Equatable { @StatedReason var reason: FailureReason? }
        let typed = Holder(reason: .ended(.workerExited))
        #expect(try Self.sent(typed) == typed)
        #expect(try Self.sent(Holder(reason: nil)) == Holder(reason: nil))
        #expect(try Self.published(typed).reason == .text(HostText(host: MachineEnd.workerExited.description)))
        let unknown = Data(#"{"reason":{"aLaterReason":{}}}"#.utf8)
        #expect(try JSONDecoder().decode(Holder.self, from: unknown).reason == nil)
    }

    // Each part's sentence quotes its own reason.
    @Test func whatAnIsolationLeftOnIsWordedByTheReader() throws {
        let words = try ReaderWording.vietnamese([
            "The network stayed on: %@": "Mạng vẫn bật: %@", "%@ did not stop.": "%@ không dừng.",
        ])
        let left = Explanation(
            IsolationLeftOn([
                IsolationReport.Failure(part: .network, reason: .machine(.didNotStop("dev"))),
                IsolationReport.Failure(part: .shares, reason: .machine(.didNotStop("dev"))),
            ]))
        #expect(
            left.description == "The network stayed on: dev did not stop.\nShared folders stayed on: dev did not stop.")
        #expect(left.explanation(in: words).description.hasPrefix("Mạng vẫn bật: dev không dừng.\n"))
    }

    @Test func aGuestAgentsProblemIsWordedByTheReader() throws {
        let words = try ReaderWording.vietnamese(["The guest agent has not answered yet.": "Chưa trả lời."])
        let reason = FailureReason.guestAgent(.notAnsweredYet)
        #expect(try Self.sent(reason).description(in: words) == "Chưa trả lời.")
        let silence = GuestSilence(agentSilentFor: .seconds(41), quietFor: .seconds(41), answeredSinceStart: true)
        #expect(
            GuestAgentProblem.nothingAnswered(silence).text(in: .english).description
                == "Nothing answered in the guest. \(silence)")
    }

    // English is the same on every Mac, whatever its region.
    @Test func englishHasFixedFormats() throws {
        let words = Wording.english
        #expect(words.locale.identifier == "en_US_POSIX")
        #expect(words.fileSize(12_345_678_901) == "12.35 GB")
        #expect(words.binarySize(1_610_612_736) == "1.5 GiB")
        #expect(words.duration(.seconds(90)) == "1 minute, 30 seconds")
        #expect(words.list(["a", "b", "c"]) == "a, b, and c" && words.list(["a", "b"]) == "a and b")
        #expect(words.alternatives(["a", "b"]) == "a or b")
        #expect(words.day(Date(timeIntervalSince1970: 1_000_000_000)) == "2001-09-09")
        #expect(words.moment(Date(timeIntervalSince1970: 1_000_000_000)) == "2001-09-09T01:46:40Z")

        let vietnamese = try ReaderWording.vietnamese([:])
        #expect(vietnamese.fileSize(12_345_678_901).contains("12,35"))
        #expect(vietnamese.binarySize(1_610_612_736) == "1,5 GiB")
    }

    @Test func anAutomaticSnapshotIsNamedInTheReadersLanguageUntilItIsRenamed() throws {
        let words = try ReaderWording.vietnamese(["Daily snapshot": "Ảnh chụp nhanh hằng ngày"])
        var record = SnapshotRecord(
            name: "Daily snapshot", includesMemory: false, origin: .schedule(.daily),
            hardware: MachineHardware(cpuCount: 2, memorySize: 4 << 30, diskSize: 32 << 30, display: nil))
        #expect(record.name(in: words) == "Ảnh chụp nhanh hằng ngày" && record.name(in: .english) == "Daily snapshot")
        record.name = "Before the exam"
        #expect(record.name(in: words) == "Before the exam")
    }

    // A machine that roams, or a person who travels, brings names another time zone's clock wrote.
    @Test func anAutomaticSnapshotOfAnotherTimeZoneIsStillNamedByTheReader() throws {
        let words = try ReaderWording.vietnamese(["Before %@, %@": "Trước %1$@, %2$@"])
        let origin = SnapshotOrigin.codeSession(agent: .claude, at: Date(timeIntervalSince1970: 1_000_000_000))
        #expect(origin.name("Before Claude Code, 2001-09-08 14:46", in: words).hasPrefix("Trước Claude Code, 2001-"))
        #expect(origin.name("Before Claude Code, 2001-09-09 14:46", in: words).hasPrefix("Trước Claude Code, 2001-"))
        #expect(origin.name("Before Claude Code", in: words) == "Before Claude Code")
        #expect(origin.name("Before the exam, 2001-09-08 14:46", in: words) == "Before the exam, 2001-09-08 14:46")
    }

    // A status holds the cause between OSMates' processes; the API's JSON has its English alone (ADR-0275).
    @Test func thePublishedJSONHasAReasonsEnglish() throws {
        let folder = SharedFolder(name: "work", folder: URL(filePath: "/work"))
        let share = ShareStatus(share: folder, problem: .servedShare(.protected("/work")))
        let forward = ForwardStatus(
            forward: PortForward(hostPort: 8080, guestPort: 80), state: .unavailable(.forwarding(.notBoundYet)))
        let clipboard = ClipboardStatus(
            sharing: .both, channel: .unavailable(.noClipboard(.machinePaused(.person))),
            lastCarry: ClipboardTransfer(
                direction: .toMac, parts: [], bytes: 0, leftOut: [ClipboardLeftOut(.files, .filesNotListed)]))
        let snapshot = SnapshotReference(id: UUID(), name: "Daily snapshot", origin: .schedule(.daily))
        let left = IsolationReport.Failure(part: .usbDevices, reason: .machine(.didNotStop("dev")))
        #expect(try Self.sent(left) == left)
        #expect(
            try Self.published(left)
                == IsolationReport.Failure(part: .usbDevices, reason: FailureReason("dev did not stop.")))
        #expect(try Self.sent(share) == share && Self.sent(forward) == forward)
        #expect(try Self.sent(clipboard) == clipboard && Self.sent(snapshot) == snapshot)

        #expect(try Self.published(share).problem == .text(HostText(host: ShareProblem.protected("/work").description)))
        #expect(try Self.published(forward).state == .unavailable("not bound yet"))
        #expect(
            try Self.published(clipboard).channel == .unavailable("the machine is paused: \(PauseReason.person)"))
        #expect(
            try Self.published(clipboard).lastCarry?.leftOut
                == [ClipboardLeftOut(.files, FailureReason(ClipboardError.filesNotListed.description))])
        #expect(try Self.published(snapshot) == SnapshotReference(id: snapshot.id, name: "Daily snapshot"))
    }

    @Test(arguments: [
        (CreationFailure.notInTime(.desktop), "The desktop was not installed in time."),
        (.notInTime(.linux(.fedoraServer)), "Fedora was not installed in time."),
        (.notInTime(.linux(.ubuntuServer)), "Ubuntu was not installed in time."),
        (.stopped(.xcode), "macOS was stopped before Xcode was set up."),
        (.stopped(.desktop), "The desktop's set-up was stopped before it finished."),
        (.stopped(.windows), "Windows was stopped before Setup finished."),
        (
            .desktopStopped(hasLog: true),
            "The desktop's set-up stopped before it finished; the console log has what it printed."
        ),
        (
            .templateStopped(hasLog: true),
            "The template's set-up stopped before it finished; the console log has what it printed."
        ),
        (
            .installerStopped("Fedora", hasLog: true),
            "Fedora stopped before its installation finished; the console log says how far."
        ),
        (.xcodeStepDidNotRun(.firstLaunch, "no agent"), "Xcode's first launch did not run: no agent"),
    ])
    func aCreationsFailureInEnglish(_ failure: CreationFailure, says english: String) {
        #expect(failure.description == english)
    }

    // The guest's own words stay marked as the guest's.
    @Test func whatASetUpSaidStaysTheGuests() {
        #expect(
            FailureReason.creation(.desktopSaid("apt: exit 100")).text
                == "The desktop's set-up said \(guest: "apt: exit 100"); the console log has what it printed.")
        #expect(
            FailureReason.creation(.templateSaid("exit 1")).text
                == "The template's set-up said \(guest: "exit 1"); the console log has what it printed.")
        #expect(
            FailureReason.creation(.installerSaid(.fedoraServer, "selinux: exit 255")).text
                == "Fedora's installation said \(guest: "selinux: exit 255"); the console log has what it printed.")
    }

    private static func sent<Value: Codable>(_ value: Value) throws -> Value {
        try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(value))
    }

    private static func published<Value: Codable>(_ value: Value) throws -> Value {
        let encoder = JSONEncoder()
        encoder.userInfo[HostText.formKey] = HostText.Form.escaped
        encoder.userInfo[Explanation.formKey] = PublishedErrorForm()
        encoder.dateEncodingStrategy = .iso8601
        return try PublishedJSON.decoder().decode(Value.self, from: encoder.encode(value))
    }
}
