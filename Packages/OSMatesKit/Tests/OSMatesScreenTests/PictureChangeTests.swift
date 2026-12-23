import CoreVideo
import OSMatesTesting
import Testing

@testable import OSMatesScreen

@Suite struct PictureChangeTests {
    // The encoder's own format, without its hardware.
    static func picture(_ picture: TestPicture, _ number: Int) throws -> CVPixelBuffer {
        let image = try #require(picture.draw(number))
        let data = try #require(image.dataProvider?.data) as Data
        return try buffer(width: picture.width, height: picture.height) { x, y in data[(y * picture.width + x) * 4 + 1]
        }
    }

    static func buffer(
        width: Int, height: Int, blue: UInt8 = 128, _ luma: (Int, Int) -> UInt8
    ) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &made)
        let buffer = try #require(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        for y in 0..<height {
            for x in 0..<width { base.storeBytes(of: luma(x, y), toByteOffset: y * row + x, as: UInt8.self) }
        }
        let colours = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1))
        memset(colours, Int32(blue), CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * (height / 2))
        return buffer
    }

    @Test func onlyWhatIsNewCounts() throws {
        let (width, height) = (960, 600)
        let all = width / PictureChange.side * height
        var change = PictureChange()
        let scroll = TestPicture(.scroll, width: width, height: height)
        let first = change.pieces(in: try Self.picture(scroll, 1)).new
        #expect(first > all / 2 && first < all)
        #expect(change.pieces(in: try Self.picture(scroll, 1)) == .init())
        // Eight rows come in at an edge, and the row of blocks at the top stays.
        #expect(change.pieces(in: try Self.picture(scroll, 2)).new < all / 10)
        // 80 rows further, both ways, and then 96, which the encoder doesn't find.
        #expect(change.pieces(in: try Self.picture(scroll, 12)).new < all / 5)
        #expect(change.pieces(in: try Self.picture(scroll, 2)).new < all / 5)
        #expect(change.pieces(in: try Self.picture(scroll, 14)).new > all / 2)
        #expect(change.pieces(in: try Self.picture(TestPicture(.pages, width: width, height: height), 4)).new > all / 2)

        change = PictureChange()
        let typing = TestPicture(.typing, width: width, height: height)
        _ = change.pieces(in: try Self.picture(typing, 1))
        #expect((1..<200).contains(change.pieces(in: try Self.picture(typing, 2)).new))
    }

    @Test func aPictureThatDiffersInColourAloneIsAnother() throws {
        let one = try Self.buffer(width: 200, height: 100) { _, _ in 90 }
        #expect(PictureChange.isSame(one, try Self.buffer(width: 200, height: 100) { _, _ in 90 }))
        #expect(!PictureChange.isSame(one, try Self.buffer(width: 200, height: 100, blue: 90) { _, _ in 90 }))
        #expect(
            !PictureChange.isSame(
                one, try Self.buffer(width: 200, height: 100) { x, y in x == 199 && y == 99 ? 91 : 90 }))
    }

    @Test func aPictureNarrowerThanAPieceCountsAsNew() throws {
        var change = PictureChange()
        #expect(change.pieces(in: try Self.buffer(width: 32, height: 40) { _, _ in 90 }) == .init(changed: 40, new: 40))
    }
}
