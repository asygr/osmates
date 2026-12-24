import Foundation
import Testing

@testable import OSMatesScreen

// The pacer against a made link: a queue served at `rate`, `roundTrip` long. Returns each frame's age on arrival.
private func run(
    rate: (Double) -> Double, roundTrip: Double, seconds: Double, scene: (Double) -> Double = { _ in 1 }
) -> (ages: [(at: Double, age: Double)], bytes: Int, capacity: Double) {
    var pacer = Pacer()
    var (free, now, sequence, bytes) = (0.0, 0.0, UInt32(0), 0)
    var acks: [(at: Double, sequence: UInt32)] = []
    var ages: [(Double, Double)] = []
    pacer.measured(roundTrip: roundTrip, at: 0)
    while now < seconds {
        // A ping waits in the same queue.
        if Int(now * 1000) % 500 == 0 { pacer.measured(roundTrip: roundTrip + max(0, free - now), at: now) }
        while let next = acks.first, next.at <= now {
            _ = pacer.done(next.sequence, held: 0, at: next.at)
            acks.removeFirst()
        }
        if Int(now * 1000) % 16 == 0, pacer.wait(at: now) <= 0.0005 {
            let size = Int(pacer.encoderRate / 60 / 8 * scene(now))
            sequence += 1
            pacer.sent(sequence, bytes: size, at: now)
            free = max(free, now) + Double(size) * 8 / rate(now)
            acks.append((free + roundTrip, sequence))
            ages.append((now, free + roundTrip / 2 - now))
            bytes += size
        }
        now += 0.001
    }
    return (ages, bytes, pacer.capacity)
}

@Suite struct PacerTests {
    @Test(arguments: [(5e6, 0.06), (5e6, 0.15), (20e6, 0.06), (20e6, 0.15), (1e6, 0.3)])
    func fillsTheLinkAndStaysFresh(_ rate: Double, _ roundTrip: Double) {
        let result = run(rate: { _ in rate }, roundTrip: roundTrip, seconds: 20)
        #expect(abs(result.capacity - rate) / rate < 0.25, "\(result.capacity)")
        #expect(Double(result.bytes) * 8 / 20 > 0.5 * min(rate, 20e6))
        let late = result.ages.filter { $0.at > 2 }.map(\.age).max() ?? 1
        #expect(late < roundTrip / 2 + 0.06)
    }

    @Test func aLinkThatDropsToAQuarterRecovers() {
        let result = run(rate: { $0 < 10 ? 20e6 : 5e6 }, roundTrip: 0.06, seconds: 20)
        #expect(result.ages.map(\.age).max() ?? 1 < 0.4)
        #expect(result.ages.filter { $0.at > 11 }.map(\.age).max() ?? 1 < 0.1)
    }

    @Test func aSceneOfLargeFramesNeverPilesUp() {
        let result = run(rate: { _ in 5e6 }, roundTrip: 0.06, seconds: 20, scene: { Int($0) % 3 == 0 ? 8 : 0.2 })
        #expect(result.ages.map(\.age).max() ?? 1 < 0.45)
    }

    @Test func onlyTheOldestFrameCanBeAnswered() {
        var pacer = Pacer()
        for sequence in 1...2 as ClosedRange<UInt32> { pacer.sent(sequence, bytes: 5000, at: 0) }
        #expect(!pacer.done(2, held: 0, at: 1) && !pacer.done(3, held: 0, at: 1))
        #expect(pacer.done(1, held: 0, at: 1) && !pacer.done(1, held: 0, at: 1) && pacer.done(2, held: 0, at: 1))
    }

    // A viewer that says a frame took hours, or no time, moves the pace and nothing else.
    @Test(arguments: [0, 1e-9, 1e6]) func anyAnswerLeavesANumber(_ time: Double) {
        var (pacer, quantizer) = (Pacer(), Quantizer())
        for sequence in 1...200 as ClosedRange<UInt32> {
            pacer.sent(sequence, bytes: 200_000, at: Double(sequence))
            _ = pacer.done(sequence, held: 4000, at: Double(sequence) + time)
        }
        #expect(pacer.capacity.isFinite && pacer.capacity >= pacer.limits.minimumCapacity)
        quantizer.prepare(PictureChange.Pieces(changed: 90_000, new: 90_000), capacity: pacer.capacity)
        quantizer.sharpen(capacity: pacer.capacity)
        #expect(quantizer.value <= Quantizer.coarsest)
    }
}
