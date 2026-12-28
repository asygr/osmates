import Foundation

// What a handed Android image zip says of itself in its verified boot data. The key that signs it is public, so none of
// this says who made the file.
public struct AndroidImage: Codable, Hashable, Sendable {
    public static let product = "aosp_cf_arm64_only_phone"
    // The Android versions OSMates knows, by the name the boot data gives, with their API levels.
    public static let apiLevels = ["17": 37]
    // The security patch of the oldest build that was started here: the boot configuration names parts that older ones
    // call something else (ADR-0298).
    public static let oldestSecurityPatch = "2026-12-05"

    public var version: String
    public var build: String
    public var buildID: String
    // As yyyy-MM-dd.
    public var securityPatch: String
    // The kernel's, when its header names one.
    public var pageSize: Int?

    public init(version: String, build: String, buildID: String, securityPatch: String, pageSize: Int?) {
        self.version = version
        self.build = build
        self.buildID = buildID
        self.securityPatch = securityPatch
        self.pageSize = pageSize
    }

    public var apiLevel: Int? { Self.apiLevels[version] }

    // The images of a zip that a machine's disk can hold, in the order they are checked: each is vouched for by one
    // before it. A machine's userdata starts blank.
    public enum Partition: String, Codable, Hashable, Sendable, CaseIterable {
        case vbmeta
        case vbmetaSystem = "vbmeta_system"
        case vbmetaSystemDLKM = "vbmeta_system_dlkm"
        case vbmetaVendorDLKM = "vbmeta_vendor_dlkm"
        case boot
        case initBoot = "init_boot"
        case vendorBoot = "vendor_boot"
        case pvmfw
        case `super`

        public var fileName: String { "\(rawValue).img" }

        // What every start reads. The others are needed only when the boot data names them.
        public static let required: Set<Self> = [.vbmeta, .boot, .initBoot, .vendorBoot, .super]
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(String.self, forKey: .version)
        build = try container.decode(String.self, forKey: .build)
        buildID = try container.decode(String.self, forKey: .buildID)
        securityPatch = try container.decode(String.self, forKey: .securityPatch)
        pageSize = try container.decodeIfPresent(Int.self, forKey: .pageSize)
        guard Self.apiLevels[version] != nil, Self.isPlain(build), Self.isPlain(buildID),
            Self.isDate(securityPatch), pageSize.map({ [4096, 16384, 65536].contains($0) }) ?? true
        else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "not an Android image's facts"))
        }
    }

    // A name of the boot data that may go into a sentence.
    public static func isPlain(_ text: String) -> Bool {
        (1...64).contains(text.utf8.count)
            && text.utf8.allSatisfy {
                switch $0 {
                case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                    UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "-"):
                    true
                default: false
                }
            }
    }

    public static func isDate(_ text: String) -> Bool {
        text.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil
    }
}

extension AndroidImage: Worded {
    // Never who made it: anyone can sign with the key.
    public func description(in words: Wording) -> String {
        words(
            "Matches its own verified boot data. Android \(version), build \(build), security patch \(securityPatch).")
    }

    // The build page's name for the zip, N being the build.
    public static let archiveName = "aosp_cf_arm64_only_phone-img-N.zip"
}

// Why a zip's bytes can't be taken as an archive.
public enum ZIPProblem: String, Codable, Hashable, Sendable, Error, CaseIterable {
    case notAnArchive
    case truncated
    case malformed
    case unsupported
    case unsafeName
    case duplicateName
    case overlapping
    case tooLarge
    case checksum
}

public enum AndroidImageProblem: Codable, Hashable, Sendable, Error {
    case archive(ZIPProblem)
    case missing(AndroidImage.Partition)
    case tooLarge(AndroidImage.Partition)
    // A sparse image whose chunks are damaged.
    case damagedImage(AndroidImage.Partition)
    case damagedBootData(AndroidImage.Partition)
    case unsigned(AndroidImage.Partition)
    // Signed with a key other than AOSP's public test key.
    case otherKey(AndroidImage.Partition)
    case badSignature(AndroidImage.Partition)
    case verificationOff(AndroidImage.Partition)
    // Nothing the signatures cover names it.
    case notCovered(AndroidImage.Partition)
    // The signatures cover a partition OSMates would neither check nor write.
    case notChecked(String)
    // The hashtrees the guest checks `super` with, by the partition inside it.
    case noHashtree(String)
    case changed(AndroidImage.Partition)
    case mixedBuilds
    case otherProduct(String)
    case otherBuildType(String)
    case unknownVersion(String)
    // By its security patch.
    case tooOld(String)
    case missingFact

    // The child's line is checked again: its text goes into a sentence.
    var isPlain: Bool {
        switch self {
        case .notChecked(let name), .noHashtree(let name), .otherProduct(let name), .otherBuildType(let name),
            .unknownVersion(let name), .tooOld(let name):
            AndroidImage.isPlain(name)
        default: true
        }
    }
}

extension AndroidImageProblem: Worded {
    public func description(in words: Wording) -> String {
        switch self {
        case .archive(.notAnArchive): words("The file is not a zip archive.")
        case .archive(.truncated): words("The zip archive ends early. Its download may not have finished.")
        case .archive(.malformed), .archive(.duplicateName), .archive(.overlapping):
            words("The zip archive is damaged.")
        case .archive(.unsupported):
            words("The zip archive is encrypted, split or compressed in a way OSMates does not read.")
        case .archive(.unsafeName): words("The zip archive names a file outside its own folder.")
        case .archive(.tooLarge): words("The zip archive holds more than an Android image does.")
        case .archive(.checksum): words("A file in the zip archive does not match its checksum.")
        case .missing(let partition):
            words("The file is not a complete Android image: it has no \(partition.fileName).")
        case .tooLarge(let partition): words("\(partition.fileName) is larger than OSMates takes.")
        case .damagedImage(let partition): words("\(partition.fileName) is damaged.")
        case .damagedBootData(let partition):
            words("The verified boot data of \(partition.fileName) is damaged.")
        case .unsigned(let partition): words("The verified boot data of \(partition.fileName) is not signed.")
        case .otherKey(let partition):
            words(
                "\(partition.fileName) is signed with another key than the public test key of Android's virtual devices."
            )
        case .badSignature(let partition):
            words("The verified boot data of \(partition.fileName) does not match its signature.")
        case .verificationOff(let partition):
            words("\(partition.fileName) turns Android's verified boot off.")
        case .notCovered(let partition):
            words("The verified boot data says nothing of \(partition.fileName).")
        case .notChecked(let name):
            words("The verified boot data names the \(name) partition, which OSMates does not check.")
        case .noHashtree(let name): words("The verified boot data says nothing of the \(name) partition.")
        case .changed(let partition):
            words("\(partition.fileName) does not match the verified boot data: it was changed or is damaged.")
        case .mixedBuilds: words("The file mixes parts of different Android builds.")
        case .otherProduct(let product):
            words("The file is an Android image for \(product). OSMates runs \(AndroidImage.product).")
        case .otherBuildType(let type):
            words("The file is a \(type) build of Android. OSMates runs the userdebug build.")
        case .unknownVersion(let version):
            words("The file holds Android \(version), which this version of OSMates does not know.")
        case .tooOld(let patch):
            words(
                """
                This Android build is older than OSMates runs. Its security patch is \(patch), and the oldest OSMates \
                takes is \(AndroidImage.oldestSecurityPatch).
                """)
        case .missingFact:
            words("The verified boot data does not name the image's Android version, build and security patch.")
        }
    }

    // With the creation that waits for another file, when one does.
    public func explanation(creation: String?, in words: Wording = .english) -> Explanation {
        let problem = HostText(host: description(in: words))
        let actions: [RecoveryAction] =
            [.openPage(.androidBuilds)] + (creation.map { [.resumeCreation(name: $0, file: .androidImage)] } ?? [])
        if case .tooOld = self {
            return words.explanation(
                stating: problem,
                suggestion: """
                    Download \(AndroidImage.archiveName) of the newest build on the public build page of the Android \
                    Open Source Project.
                    """,
                actions: actions, kind: .wrongInput)
        }
        return words.explanation(
            stating: problem,
            suggestion: """
                Download \(AndroidImage.archiveName) from the public build page of the Android Open Source Project.
                """,
            actions: actions, kind: .wrongInput)
    }
}

// The reader child's one line: what the zip holds, or why it is refused.
public enum AndroidImageReading: Codable, Hashable, Sendable {
    case image(AndroidImage)
    case unsuitable(AndroidImageProblem)

    private enum Line: Decodable {
        case image(AndroidImage)
        case unsuitable(AndroidImageProblem)
    }

    public init(from decoder: any Decoder) throws {
        switch try Line(from: decoder) {
        case .image(let image): self = .image(image)
        case .unsuitable(let problem) where problem.isPlain: self = .unsuitable(problem)
        case .unsuitable:
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "not a reason the reader gives")
            )
        }
    }

    public func result() throws(AndroidImageProblem) -> AndroidImage {
        switch self {
        case .image(let image): image
        case .unsuitable(let problem): throw problem
        }
    }
}
