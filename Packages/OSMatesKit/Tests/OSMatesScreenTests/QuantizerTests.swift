import Testing

@testable import OSMatesScreen

private func page(_ pieces: Int) -> PictureChange.Pieces { .init(changed: pieces, new: pieces) }

private func sharpQuantizer() -> Quantizer {
    var quantizer = Quantizer()
    while !quantizer.isSharp { quantizer.sharpen(capacity: 100e6) }
    return quantizer
}

@Suite struct QuantizerTests {
    @Test func aNewPageIsCoarserOnlyAsFarAsTheLinkNeeds() {
        func value(_ capacity: Double, pieces: Int = 25_000) -> Int {
            var quantizer = sharpQuantizer()
            quantizer.prepare(page(pieces), capacity: capacity)
            return quantizer.value
        }
        #expect(value(5e6) == Quantizer.coarse)
        #expect((Quantizer.sharp + 1..<Quantizer.coarse).contains(value(20e6)))
        #expect(value(200e6) == Quantizer.sharp)
        #expect(value(5e6, pieces: 100) == Quantizer.sharp)
    }

    @Test func aPictureThatStaysSharpensAsFastAsTheLinkTakesIt() {
        func steps(_ capacity: Double) -> [Int] {
            var quantizer = sharpQuantizer()
            quantizer.prepare(page(25_000), capacity: capacity)
            var values = [quantizer.value]
            while !quantizer.isSharp {
                quantizer.sharpen(capacity: capacity)
                values.append(quantizer.value)
            }
            return zip(values, values.dropFirst()).map(-)
        }
        #expect(steps(5e6).allSatisfy { $0 <= 3 } && steps(5e6).count <= 10)
        #expect(steps(20e6).count <= 3)
    }

    @Test func newPagesOneAfterTheOtherGetCoarserStill() {
        var quantizer = sharpQuantizer()
        let values = (0..<4).map { _ in
            quantizer.prepare(page(45_000), capacity: 5e6)
            quantizer.encoded(bytes: 170_000, new: 45_000, room: 8000)
            return quantizer.value
        }
        #expect(values == [Quantizer.coarse, Quantizer.coarsest, Quantizer.coarsest, Quantizer.coarsest])
        quantizer.sharpen(capacity: 5e6)
        quantizer.prepare(page(45_000), capacity: 5e6)
        #expect(quantizer.value < Quantizer.coarsest, "a page after one that was read")
        quantizer.prepare(page(100), capacity: 5e6)
        quantizer.encoded(bytes: 500, new: 100, room: 8000)
        #expect(quantizer.value <= Quantizer.range.upperBound)
    }
}
