import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Testing

@testable import OSMatesImages

// Someone with the store's credential puts one object at a place the store's Macs read or list, in each shape that is
// none of the store's, then loses the credential. Every Mac goes on without finding it in the bucket (ADR-0260 points
// 6, 7, 14 and 26).
@Suite(.timeLimit(.minutes(1))) struct RoamingPlantedObjectTests {
    typealias Mac = RoamingTests.Mac

    // Its key in the store, from box's roamingID and the joining Mac's device ID.
    struct Place: Sendable {
        let name: String
        let key: @Sendable (_ roamingID: String, _ joining: String) -> String

        static let roster = [(1, "first"), (2, "middle"), (3, "newest"), (4, "next"), (9, "far")].map { number, name in
            Place(name: "the \(name) roster") { _, _ in RoamingObjectKey.roster(number) }
        }
        static let pointer = Place(name: "the pointer") { id, _ in RoamingObjectKey.pointer(id) }
        static let another = String(repeating: "5", count: 32)
        static let all =
            roster + [
                Place(name: "store.json") { _, _ in RoamingObjectKey.store },
                Place(name: "the epoch's key protector") { id, _ in RoamingObjectKey.keyProtector(id, epoch: 2) },
                Place(name: "the next key protector") { id, _ in RoamingObjectKey.keyProtector(id, epoch: 3) },
                Place(name: "the last key protector") { id, _ in
                    RoamingObjectKey.keyProtector(id, epoch: RoamingObjectKey.lastEpoch)
                },
                Place(name: "a key protector of no machine") { _, _ in
                    RoamingObjectKey.keyProtector(another, epoch: 1)
                },
                pointer,
                Place(name: "a pointer of no machine") { _, _ in RoamingObjectKey.pointer(another) },
                Place(name: "a manifest nothing names") { id, _ in RoamingObjectKey.manifest(id, another + another) },
                Place(name: "the joining Mac's request") { _, joining in RoamingObjectKey.request(joining) },
                Place(name: "a request of no Mac") { _, _ in RoamingObjectKey.request(another) },
            ]

        // Names no object of the store has, which its listings meet: a character XML 1.0 doesn't take, a mark that
        // combines with the slash before it, and a segment no request can name.
        static let strays =
            ["rosters/", "requests/", "machines/"].flatMap { folder in
                ["\u{1}", "\u{301}5.json", "../5.json"].map { stray in
                    Place(name: "\(folder)\(stray.debugDescription)") { _, _ in folder + stray }
                }
            } + [
                Place(name: "a control character in the machine") { id, _ in RoamingObjectKey.machine(id) + "keys/\u{1}"
                },
                Place(name: "a mark in the machine") { id, _ in RoamingObjectKey.machine(id) + "keys/\u{301}1.json" },
                Place(name: "a parent of the machine") { id, _ in RoamingObjectKey.machine(id) + "../1.json" },
            ]
    }

    enum Shape: CaseIterable, Sendable {
        case empty, notJSON, emptyObject, anotherKind, pastTheLimit, archived, undecodable

        func put(in fake: FakeS3, at key: String, another: Data) {
            switch self {
            case .empty: fake.put(Data(), at: key)
            case .notJSON: fake.put(Data("\u{0}not JSON".utf8), at: key)
            case .emptyObject: fake.put(Data("{}".utf8), at: key)
            case .anotherKind: fake.put(another, at: key)
            case .pastTheLimit: fake.put(Data(count: RoamingObjectKey.smallObjectLimit + 1), at: key)
            case .archived: fake.put(Data("{}".utf8), at: key, as: .archived)
            case .undecodable: fake.put(Data("{}".utf8), at: key, as: .undecodable)
            }
        }
    }

    struct Planted: Sendable, CustomTestStringConvertible {
        let place: Place
        let shape: Shape

        var testDescription: String { "\(shape) at \(place.name)" }
    }

    static let planted =
        Place.all.flatMap { place in Shape.allCases.map { Planted(place: place, shape: $0) } }
        + Place.strays.map { Planted(place: $0, shape: .emptyObject) }

    private static func plant(_ planted: Planted, in fake: FakeS3, roamingID: String, joining: Mac) throws {
        let key = RoamingTests.key(planted.place.key(roamingID, try joining.me))
        // The store's own, signed by one of its Macs, at another place than its own.
        let other = key.hasSuffix("pointer.json") ? RoamingObjectKey.roster(2) : RoamingObjectKey.pointer(roamingID)
        planted.shape.put(in: fake, at: key, another: try #require(fake.object(at: RoamingTests.key(other))))
    }

    private func step<T>(_ name: String, _ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch {
            Issue.record("\(name): \(error)")
            throw error
        }
    }

    @Test(arguments: planted) func aPlantedObjectLeavesTheStoresMacsToGoOn(_ planted: Planted) async throws {
        let (a, b, c, d) = (Mac("Studio"), Mac("Air"), Mac("Mini"), Mac("Book"))
        let fake = try await RoamingMachineTests.store(a, b, c)
        _ = try await b.devices()
        let id = RoamingMachineTests.linux("box", on: a, chunks: [1, 2])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        try Self.plant(planted, in: fake, roamingID: roamingID, joining: d)

        a.library.change(id) { $0.disks["disk.img"] = RoamingMachineTests.disk([3, 2]) }
        if planted.place.name == Place.pointer.name {
            // Nothing tells the machine's Mac who has the machine, until the person says so there.
            for refused in [
                await RoamingMachineTests.problem { try await a.checkpoint("box") },
                await RoamingMachineTests.problem { try await a.park("box") },
                await RoamingMachineTests.problem { try await b.moveHere(roamingID) },
            ] {
                guard case .objectUnverified(_, RoamingObjectKey.pointer(roamingID), _) = refused else {
                    Issue.record("\(String(describing: refused))")
                    return
                }
            }
            _ = try await step("an enable") { try await a.enable("box") }
        }
        _ = try await step("a checkpoint") { try await a.checkpoint("box") }
        await a.roaming.historiesEnded()
        _ = try await step("a park") { try await a.park("box") }
        _ = try await step("a move here") { try await b.moveHere("box") }
        #expect(b.library.machine(id)?.disks["disk.img"]?.bytes == RoamingMachineTests.disk([3, 2]).bytes)
        b.library.change(id) { $0.disks["disk.img"] = RoamingMachineTests.disk([4, 2]) }
        _ = try await step("the next checkpoint") { try await b.checkpoint("box") }
        await b.roaming.historiesEnded()
        _ = try await step("a removal") { try await b.remove(c) }
        _ = try await step("a new access key") {
            try await a.roaming.roaming(.replaceCredential(store: "home", accessKeyID: "AKIDNEW", secret: "secret"))
        }
        _ = try await step("a new Mac's add") { try await d.add(fake) }
        _ = try await step("a join") { try await d.join() }
        _ = try await step("an approval") { try await b.approve(d) }
        _ = try await step("a park after the removal") { try await b.park("box") }
        _ = try await step("the new Mac's move here") { try await d.moveHere("box") }
        #expect(d.library.machine(id)?.disks["disk.img"]?.bytes == RoamingMachineTests.disk([4, 2]).bytes)
        for mac in [a, b, d] {
            let devices = try await step("a listing") { try await mac.devices() }
            #expect(devices.macs.map(\.name) == ["Studio", "Air", "Book"] && devices.problem == nil)
        }
        _ = try await step("a status") { try await a.status() }
        _ = try await step("a disable") { try await d.machine(.disable(machine: "box", local: false)) }
    }

    // Over a roster with a later one after it, which Laptop never read: Laptop deletes what is there and signs none of
    // its own in its place, until a Mac that holds the roster puts it back.
    @Test(arguments: Shape.allCases) func anObjectOverARosterGivesItsPlaceToNoOther(_ shape: Shape) async throws {
        let (a, b, c) = (Mac("Studio"), Mac("Laptop"), Mac("Mini"))
        let fake = try await RoamingMachineTests.store(a, b)
        try await RoamingTests.joined(c, fake, approvedBy: a)
        _ = try await a.remove(c)
        RoamingMachineTests.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        let three = Place(name: "roster 3") { _, _ in RoamingObjectKey.roster(3) }
        try Self.plant(Planted(place: three, shape: shape), in: fake, roamingID: roamingID, joining: c)

        let refused = await RoamingMachineTests.problem { try await b.remove(a) }

        #expect(refused == .rosterMissing(store: "home", number: 3))
        #expect(fake.object(at: RoamingTests.key("rosters/3.json")) == nil)
        _ = try await a.approve(b)
        #expect(try await b.remove(a).roster == 5)
    }

    // Two that a move can't do without, named so that the person can find them: a chunk with no bytes to give, and an
    // object kept with its writer's own key, which S3 refuses with no code of its own.
    @Test func anErrorNamesTheObjectInTheWay() async throws {
        let (a, b) = (Mac("Studio"), Mac("Air"))
        let fake = try await RoamingMachineTests.store(a, b)
        RoamingMachineTests.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        _ = try await a.park("box")
        let chunk = try #require(RoamingMachineTests.objects(fake, "chunks").first)
        let bytes = try #require(fake.object(at: chunk))
        let relative = String(chunk.dropFirst(RoamingTests.prefix.count + 1))

        fake.put(bytes, at: chunk, as: .archived)
        let archived = await RoamingMachineTests.problem { try await b.moveHere(roamingID) }
        #expect(archived == .storeDamaged(store: "home", reason: .withheld(key: relative, .archived)))
        fake.put(bytes, at: chunk)

        let pointer = RoamingMachineTests.pointerKey(roamingID)
        fake.put(try #require(fake.object(at: pointer)), at: pointer, as: .customerKey)
        let refused = await RoamingMachineTests.problem { try await b.moveHere(roamingID) }
        guard case .storeRefused("home", 400, _, _, let key, _) = refused else {
            Issue.record("\(String(describing: refused))")
            return
        }
        #expect(key == RoamingObjectKey.pointer(roamingID))
        #expect(refused?.explanation.description.contains(RoamingObjectKey.pointer(roamingID)) == true)
    }

    // The pointer is gone and a manifest can't be read: only one that verifies says the machine went on elsewhere.
    @Test(arguments: [Shape.pastTheLimit, .archived, .undecodable])
    func aManifestWithNoBytesNeverKeepsALostPointerLost(_ shape: Shape) async throws {
        let a = Mac("Studio")
        let fake = try await RoamingMachineTests.store(a)
        RoamingMachineTests.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        fake.delete(at: RoamingMachineTests.pointerKey(roamingID))
        let key = RoamingTests.key(RoamingObjectKey.manifest(roamingID, Place.another + Place.another))
        switch shape {
        case .pastTheLimit: fake.put(Data(count: (64 << 20) + 1), at: key)
        case .archived: fake.put(Data("{}".utf8), at: key, as: .archived)
        default: fake.put(Data("{}".utf8), at: key, as: .undecodable)
        }

        #expect(try await a.enable("box").place == .thisMac)
    }
}
