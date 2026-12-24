import Foundation

// What is wrong with a store, as the end of its problem's sentence says it (ADR-0260 point 26).
public enum RoamingStoreReason: Codable, Hashable, Sendable {
    // The provider's words or macOS's.
    case said(String)
    case prefixInvalid(longest: Int)
    case notAnEndpoint(String)
    case notARegion(String)
    case notABucket(String)
    case bucketNeedsPathStyle(String)
    case noHostNameForBucket(String)
    case plainHTTP
    case googleCloudStorage
    case digitalOceanSpaces
    case multiRegionAccessPoint
    case otherStoresKey
    case noAccessKey
    case slowedDown
    case providerFailed
    case writesKeptConflicting
    case unusableAnswer
    case withheld(key: String?, WithheldObject)
    case objectMissing(key: String)
    case recordGone
    case otherFirstRoster
    case firstRosterMissing
    case rostersKeptChanging
    case rostersReplacedByJoin
    case otherRostersRead
    case joinRequestKeptChanging
    case tooManyMacs
    case rostersUnverified
    case noRosters
    case noPointer(machine: String)
    case pointerGone(machine: String)
    case pointerKeptChanging(machine: String)
    case keyMissing(machine: String)
    case keyKeptChanging(machine: String)
    case keysKeptChanging(machine: String)
    case keysUsedUp(machine: String)
    case noCheckpoint
    case checkpointWithoutSettings
}

// Why the store or this Mac can't give an object's bytes, as whoever wrote it chose.
public enum WithheldObject: Codable, Hashable, Sendable, CustomStringConvertible {
    case archived
    case undecodable
    case tooLarge(limit: Int)

    // For the log and a problem's detail.
    public var description: String {
        switch self {
        case .archived: "is archived"
        case .undecodable: "doesn't decode"
        case .tooLarge(let limit): "is larger than \(limit) bytes"
        }
    }
}

extension RoamingStoreReason: ExpressibleByStringInterpolation {
    public init(stringLiteral value: String) {
        self = .said(value)
    }
}

extension RoamingStoreReason: Worded {
    public var isEmpty: Bool { self == .said("") }

    public func description(in words: Wording) -> String {
        switch self {
        case .said(let text): text
        case .prefixInvalid(let longest):
            words("a prefix is letters, digits, -, _, . and / between names, at most \(longest) bytes")
        case .notAnEndpoint(let address): words("\(address) is not an endpoint's address")
        case .notARegion(let region): words("\(region) is not a region")
        case .notABucket(let name): words("\(name) is not a bucket's name")
        case .bucketNeedsPathStyle(let name):
            words("\(name) can't be a host name's first label; use path-style addressing")
        case .noHostNameForBucket(let name): words("an IP address has no host name to put \(name) in")
        case .plainHTTP: words("plain HTTP goes only to this Mac")
        case .googleCloudStorage:
            words("Google Cloud Storage's S3 endpoint doesn't check the conditions of a write")
        case .digitalOceanSpaces: words("DigitalOcean Spaces doesn't check the conditions of a write")
        case .multiRegionAccessPoint: words("an S3 Multi-Region Access Point replicates writes between Regions")
        case .otherStoresKey: words("that access key opens another store")
        case .noAccessKey: words("this Mac keeps no access key for it")
        case .slowedDown: words("it is slowing this Mac's requests down")
        case .providerFailed: words("its provider failed it")
        case .writesKeptConflicting: words("writes to one object kept conflicting")
        case .unusableAnswer: words("an answer of it can't be used")
        case .withheld(let key?, .archived): words("\(key) is archived")
        case .withheld(let key?, .undecodable): words("\(key) doesn't decode")
        case .withheld(let key?, .tooLarge(let limit)): words("\(key) is larger than \(limit) bytes")
        case .withheld(nil, .archived): words("an object of it is archived")
        case .withheld(nil, .undecodable): words("an object of it doesn't decode")
        case .withheld(nil, .tooLarge(let limit)): words("an object of it is larger than \(limit) bytes")
        case .objectMissing(let key): words("\(RoamingObjectKey.words(key, in: words)) is missing")
        case .recordGone: words("its record went as soon as it was made")
        case .otherFirstRoster: words("another roster 1 took this store's place")
        case .firstRosterMissing: words("roster 1 is missing")
        case .rostersKeptChanging: words("other Macs kept changing its roster")
        case .rostersReplacedByJoin: words("a join replaced its rosters meanwhile")
        case .otherRostersRead: words("this Mac read other rosters as it joined")
        case .joinRequestKeptChanging: words("this Mac's request to join kept changing")
        case .tooManyMacs: words("its rosters name more Macs than one has room for")
        case .rostersUnverified: words("this Mac's rosters don't verify")
        case .noRosters: words("this Mac holds none of its rosters")
        case .noPointer(let machine): words("\(machine) has no pointer in the store")
        case .pointerGone(let machine): words("\(machine)'s pointer is gone")
        case .pointerKeptChanging(let machine): words("\(machine)'s pointer kept changing")
        case .keyMissing(let machine): words("\(machine)'s key is missing")
        case .keyKeptChanging(let machine): words("\(machine)'s key in the store kept changing")
        case .keysKeptChanging(let machine): words("\(machine)'s keys in the store kept changing")
        case .keysUsedUp(let machine): words("\(machine) has used up its keys")
        case .noCheckpoint: words("it holds no checkpoint")
        case .checkpointWithoutSettings: words("the checkpoint carries no settings")
        }
    }
}
