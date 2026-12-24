import Foundation
import OSMatesFakeMac
import OSMatesMobileApplication
import OSMatesMobileDemo
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesMobileKeys
import OSMatesMobileQuestions
import OSMatesMobileTesting
import OSMatesRemoteProtocol
import Testing

@testable import OSMatesMobileClient

// Recordings and the Apple Watch, by the real client.
@Suite(.timeLimit(.minutes(1))) struct RecordingTests {
    static let machine = MachineReference(macID: "", machineID: "ubuntu")

    func demo() async throws -> any MacLink {
        let demo = try DemoMac(name: "Mac", agent: agent, confirm: { _ in })
        return try await demo.connect(to: demo.paired).link
    }

    @Test func theVideoComesInParts() async throws {
        let link = try await demo()
        let page = try await link.recordings(of: "ubuntu", after: nil)
        #expect(page.isRecording && page.recordings.map(\.agent) == ["Claude Code", "Codex"])
        let recording = try #require(page.recordings.first)
        #expect(recording.videos.map(\.seconds) == [15, 9] && recording.end == .sessionEnded)
        let video = try #require(recording.videos.last?.id)
        let reference = RecordingReference(recording.id, of: Self.machine)
        let steps = try await link.steps(of: reference, after: nil).steps
        #expect(steps.count == recording.stepCount && steps.first?.place == nil)
        #expect(steps.last?.place == VideoPlace(video, at: 6))

        let first = try await link.video(video, of: reference, bytes: 0..<1000, tag: nil)
        #expect(first.data.count == 1000 && first.totalBytes > 1000 && first.data[4..<8] == Data("ftyp".utf8))
        let last = try await link.video(
            video, of: reference, bytes: (first.totalBytes - 10)..<(first.totalBytes + 90), tag: first.tag)
        #expect(last.data.count == 10 && last.tag == first.tag)
        // Another file by now.
        await #expect(throws: MacFailure.self) {
            try await link.video(video, of: reference, bytes: 0..<10, tag: "\"other\"")
        }
    }

    @Test func aMachineWithoutRecordingsSaysThatNoneAreMade() async throws {
        let page = try await demo().recordings(of: "windows", after: nil)
        #expect(page.recordings.isEmpty && !page.isRecording)
    }

    // The iPhone vouches for the Watch's keys, and the Watch then answers with its own.
    @Test func aWatchConnectsWithItsOwnKeysAndAnswers() async throws {
        let (phoneKeys, watchKeys) = (try MemoryKeys(), try MemoryKeys(hasPasscode: false))
        let server = try await TLSMac()
        defer { server.stop() }
        let secret = Data(repeating: 7, count: 32)
        server.desk.open(.scan(secret: secret))
        let code = PairingLink(
            name: "Mac Studio", tlsKeyHash: server.pin.sha256, secret: secret, addresses: [server.address.text])
        let pairing = PairingClient(keys: phoneKeys, agent: agent)
        let conversation = try await pairing.ask(
            .code(try pairing.code(in: try #require(code.url).absoluteString)), as: phone, isFirst: true)
        server.desk.answer(allows: true)
        var mac = try await conversation.allowed()
        conversation.close()

        let link = try await MacConnector(keys: phoneKeys, agent: agent).connect(to: mac).link
        defer { link.close() }
        let watch = try WatchIntroduction(
            name: "Apple Watch", model: "Watch7,1", keys: try await watchKeys.forPairing(isFirst: true))
        try await link.addWatch(watch, key: OrderKey())
        #expect(try await link.watches() == [PairedWatch(id: watch.id, name: "Apple Watch")])

        mac.deviceID = watch.id
        let connector = MacConnector(keys: watchKeys, agent: agent)
        let library = MacLibrary(store: DemoStore([mac]), connector: connector, paths: NoPaths())
        await library.start()
        // Jobs, creations and activity are not the Watch's to read, and the rest comes all the same.
        var updates = library.updates.makeAsyncIterator()
        var current: MacSnapshot?
        while current == nil, let contents = await updates.next() {
            if case .macs(let macs) = contents { current = macs.first { $0.isCurrent } }
        }
        #expect(current?.machines?.count == 3 && current?.jobs.isEmpty == true)
        let question = try #require(current?.questions.first)
        let signer = AnswerSigner(keys: watchKeys)
        let answer = try await signer.sign(.deny, to: question, of: mac, isConfirmed: false)
        let answered = try await library.read(mac.id) { link throws(MacFailure) in try await link.send(answer) }
        #expect(answered.closing?.reason == .denied && answered.closing?.by == .thisDevice)
        await #expect(throws: MacFailure.cannotConfirm) {
            try await signer.sign(QuestionAnswer(isAllowed: true), to: question, of: mac, isConfirmed: true)
        }

        try await link.removeWatch(watch.id)
        #expect(try await link.watches().isEmpty)
        await #expect(throws: MacFailure.removed) { try await connector.connect(to: mac) }
        await library.stop()
    }

    @Test func theWidgetsFileChangesInPlace() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "glance-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = GlanceFile(folder: folder)
        #expect(try await file.load() == Glance())
        let mac = Glance.Mac(
            id: "m", name: "Mac", readAt: nil, machines: [.init(id: "a", name: "A", state: .other("new"))])
        try await file.save(Glance(macs: [mac]))
        try await file.change { $0.questions = [Glance.Question(.sample())] }
        let glance = try await GlanceFile(folder: folder).load()
        #expect(glance.macs == [mac] && glance.questions.map(\.agent) == ["Codex"])
        // Neither the title nor what the agent wants is in the file.
        let text = try String(contentsOf: folder.appending(path: "Glance.json"), encoding: .utf8)
        #expect(!text.contains("Allow") && !text.contains("token"))
    }

    @Test func aBuildHasWhatItsSigningGave() {
        #expect(BuildFeatures(["OSMatesCloudContainer": "", "OSMatesAppGroup": ""]) == BuildFeatures(nil))
        let watch = BuildFeatures(["OSMatesAppGroup": "group.a"])
        #expect(watch.appGroup == "group.a" && watch.cloudContainer == nil)
    }
}
