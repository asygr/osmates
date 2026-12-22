import Foundation
import OSMatesDomain
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesRemote

// What a browser holds between requests, each of it bounded in number and time (ADR-0174).
@Suite(.timeLimit(.minutes(1))) struct WebSessionsTests {
    let passkey = TailnetWebTests.Authenticator().passkey

    @Test func aChallengeIsGoodOnceForTwoMinutesAndItsOwnLink() async {
        let start = Date.now
        let instant = Mutex(start)
        let sessions = WebSessions(now: { instant.withLock { $0 } })
        let (ticket, challenge, _) = await sessions.challenge()
        #expect(await sessions.take(ticket) == challenge)
        #expect(await sessions.take(ticket) == nil, "once")

        let (late, _, _) = await sessions.challenge()
        instant.withLock { $0 = start + 120 }
        #expect(await sessions.take(late) == nil, "after 2 minutes")

        let code = PasskeyInvite.makeCode()
        let (linked, _, user) = await sessions.challenge(for: code)
        #expect(user?.count == 16)
        #expect(await sessions.take(linked) == nil, "a link's challenge without its code")
    }

    @Test func aFullTableOfChallengesDropsTheOldest() async {
        let start = Date.now
        let instant = Mutex(start)
        let sessions = WebSessions(now: { instant.withLock { $0 } })
        var tickets: [String] = []
        for second in 0...64 {
            instant.withLock { $0 = start + Double(second) }
            tickets.append(await sessions.challenge().ticket)
        }
        #expect(await sessions.take(tickets[0]) == nil)
        for ticket in tickets.dropFirst() {
            #expect(await sessions.take(ticket) != nil)
        }
    }

    @Test func aSessionEndsAfter30IdleMinutes12HoursOrWithItsPasskey() async {
        let start = Date.now
        let instant = Mutex(start)
        let sessions = WebSessions(now: { instant.withLock { $0 } })
        await sessions.follow([passkey])
        let idle = await sessions.open(passkey.id)
        instant.withLock { $0 = start + 29 * 60 }
        #expect(await sessions.session(idle) == passkey.id)
        instant.withLock { $0 = start + 59 * 60 }
        #expect(await sessions.session(idle) == nil)

        let used = await sessions.open(passkey.id)
        for minute in stride(from: 59, to: 59 + 12 * 60, by: 20) {
            instant.withLock { $0 = start + Double(minute * 60) }
            #expect(await sessions.session(used) == passkey.id, "\(minute)")
        }
        instant.withLock { $0 = start + Double((59 + 12 * 60) * 60) }
        #expect(await sessions.session(used) == nil)

        let removed = await sessions.open(passkey.id)
        #expect(await sessions.session(removed) == passkey.id)
        await sessions.follow([])
        #expect(await sessions.session(removed) == nil)
    }

    @Test func aFullTableOfSessionsDropsTheOneUsedLongestAgoButAViewsLast() async {
        let start = Date.now
        let instant = Mutex(start)
        let sessions = WebSessions(limits: WebSessions.Limits(sessions: 3), now: { instant.withLock { $0 } })
        await sessions.follow([passkey])
        var cookies: [String] = []
        for second in 0..<3 {
            instant.withLock { $0 = start + Double(second) }
            cookies.append(await sessions.open(passkey.id))
        }
        #expect(await sessions.hold(cookies[0], ended: {}) != nil)
        instant.withLock { $0 = start + 10 }
        let fourth = await sessions.open(passkey.id)
        #expect(await sessions.session(cookies[1]) == nil)
        for cookie in [cookies[0], cookies[2], fourth] {
            #expect(await sessions.session(cookie) == passkey.id)
        }
        #expect(WebSessions.Limits().sessions == 256 && WebSessions.Limits().challenges == 64)
    }
}
