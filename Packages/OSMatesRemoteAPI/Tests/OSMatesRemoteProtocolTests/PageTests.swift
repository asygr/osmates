import Foundation
import OSMatesRemoteProtocol
import Testing

@Suite struct PageTests {
    let items = ["a", "b", "c"]

    @Test func aCursorGoesOnAfterTheLastItem() throws {
        let first = try Page(items, limit: 2, cursor: nil) { $0 }
        #expect(first.items == ["a", "b"])
        let second = try Page(items, limit: 2, cursor: first.next) { $0 }
        #expect(second.items == ["c"] && second.next == nil)
        #expect(try Page(items, limit: 3, cursor: nil) { $0 }.next == nil)
        #expect(try Page([String](), limit: nil, cursor: nil) { $0 }.items.isEmpty)
    }

    // Rather than start again and show the same things twice.
    @Test func aCursorOfSomethingThatIsGoneIsRefused() {
        #expect(throws: ProblemError.self) { try Page(items, limit: 2, cursor: "z") { $0 } }
        for limit in [0, -1, 201] {
            #expect(throws: ProblemError.self) { try Page(items, limit: limit, cursor: nil) { $0 } }
        }
    }

    @Test func aPictureThatIsTheSameIsNotSentAgain() {
        let tag = PictureTag(Data([1, 2, 3]))
        #expect(tag == PictureTag(Data([1, 2, 3])) && tag != PictureTag(Data([1, 2, 4])))
        for field in [tag.text, "*", "\"other\", W/\(tag.text)"] { #expect(tag.matches(field), "\(field)") }
        for field in ["\"other\"", "", nil] { #expect(!tag.matches(field)) }
    }

    @Test func aRangeIsTheBytesItNames() throws {
        for (field, bytes) in [
            ("bytes=0-0", 0..<1), ("bytes=4-", 4..<10), ("bytes=4-99", 4..<10), ("bytes=-3", 7..<10),
            ("bytes=-99", 0..<10),
        ] as [(String, Range<UInt64>)] {
            #expect(try ByteRange.bytes(of: field, ifRange: nil, tag: "\"a\"", size: 10) == bytes, "\(field)")
        }
        // Everything, as RFC 9110 has it for a field that isn't understood.
        for field in [nil, "bytes=", "bytes=-", "bytes=5-2", "bytes=0-1,4-5", "lines=1-2"] {
            #expect(try ByteRange.bytes(of: field, ifRange: nil, tag: "\"a\"", size: 10) == nil, "\(field ?? "")")
        }
        #expect(try ByteRange.bytes(of: "bytes=1-", ifRange: "\"b\"", tag: "\"a\"", size: 10) == nil)
        for field in ["bytes=10-", "bytes=-0", "bytes=99999999999999999999-"] {
            #expect(throws: ProblemError.self, "\(field)") {
                try ByteRange.bytes(of: field, ifRange: nil, tag: "\"a\"", size: 10)
            }
        }
    }
}
