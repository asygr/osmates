import OSMatesScreenWire
import Testing

@Suite(.timeLimit(.minutes(1))) struct InputClockTests {
    // A stream that somebody holds back and lets go later, from the first input on.
    @Test func inputHeldBackLooksOldFromTheStart() {
        // The viewer's clock is 1,000,000 ms ahead, and the way takes 30 ms each way.
        var clock = InputClock()
        #expect(clock.isTooLate(1_000_000, now: 0))
        var mark = clock.mark(at: 0)
        var isKnown = clock.answered(mark, viewerTime: 1_000_030)
        #expect(mark == 1 && isKnown)
        #expect(clock.age(ofInputAt: 1_000_100, now: 130) == 60)
        #expect(!clock.isTooLate(1_000_100, now: 130))
        #expect(clock.isTooLate(1_000_100, now: 3_200))
        #expect(!clock.isTooLate(1_000_100, now: 3_200, limit: InputClock.oldestWhenTaken))

        // Everything is held for 8 s, the answer to the first mark too.
        var held = InputClock()
        mark = held.mark(at: 0)
        isKnown = held.answered(mark, viewerTime: 1_000_030)
        #expect(isKnown && held.isTooLate(1_000_500, now: 8_500))
        // An answer made late, or a clock that lies ahead, only makes input look older.
        mark = held.mark(at: 500)
        isKnown = held.answered(mark, viewerTime: 1_009_000)
        #expect(isKnown && held.age(ofInputAt: 1_000_100, now: 130) == 60)
    }

    // Ten hours of marks between clocks that run 200 millionths apart, with 30 ms each way.
    @Test(arguments: [-0.0002, 0.0002]) func clocksThatDriftForAWorkday(_ drift: Double) {
        var clock = InputClock()
        func time(_ here: Int64) -> UInt32 { UInt32(here + 1_000_000 + Int64(Double(here) * drift)) }
        var now: Int64 = 0
        for _ in 0..<(10 * 360) {
            let isKnown = clock.answered(clock.mark(at: now), viewerTime: time(now + 30))
            #expect(isKnown)
            now += 10_000
        }
        #expect(!clock.isTooLate(time(now - 2_900), now: now))
        #expect(clock.isTooLate(time(now - 3_020), now: now))
    }

    @Test func onlyTheMarksSentAreAnsweredAndEachOnce() {
        var clock = InputClock()
        func answer(_ number: UInt32) -> Bool { clock.answered(number, viewerTime: .max) }
        #expect(!answer(0) && !answer(1))
        let first = clock.mark(at: 0)
        let second = clock.mark(at: 10_000)
        #expect(!answer(second))
        #expect(answer(first))
        #expect(!answer(first))
        #expect(answer(second))
        #expect(!answer(second + 1))
    }
}
