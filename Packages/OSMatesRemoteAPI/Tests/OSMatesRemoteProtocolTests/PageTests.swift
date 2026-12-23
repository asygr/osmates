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
}
