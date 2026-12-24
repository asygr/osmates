import Foundation
import NIOEmbedded
import OSMatesExpectations
import OSMatesPlatform
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesDomain
@testable import OSMatesRemote

// What a browser holds between requests, each of it bounded in number and time (ADR-0278).
@Suite(.timeLimit(.minutes(1))) struct BrowserSessionsTests {
    final class Time: Sendable {
        let start = Date.now
        private let passed = Mutex(0.0)
        var now: Date { start + passed.withLock { $0 } }
        func set(minutes: Double) { passed.withLock { $0 = minutes * 60 } }
        func set(seconds: Double) { passed.withLock { $0 = seconds } }
    }

    let time = Time()
    let passkey = WebAuthenticator().tailnetPasskey

    func sessions(_ limits: BrowserSessions.Limits = .init()) -> BrowserSessions {
        let time = time
        let sessions = BrowserSessions.testing(limits: limits, now: { time.now })
        sessions.follow([passkey], sequence: 1)
        return sessions
    }

    @Test func aChallengeIsGoodOnceForTwoMinutesAndItsOwnLink() {
        let sessions = sessions()
        let first = sessions.challenge()
        #expect(sessions.take(first.ticket) == first.bytes)
        #expect(sessions.take(first.ticket) == nil, "once")

        let late = sessions.challenge()
        time.set(seconds: 120)
        #expect(sessions.take(late.ticket) == nil, "after 2 minutes")

        let code = PasskeyInvite.makeCode()
        #expect(sessions.take(sessions.challenge(for: code).ticket) == nil, "a link's challenge without its code")
        #expect(sessions.take(sessions.challenge().ticket, code: code) == nil, "a sign-in's challenge for a link")
        #expect(sessions.take(sessions.challenge(for: code).ticket, code: code) != nil)
    }

    @Test func aFullTableOfChallengesDropsTheOldest() {
        let sessions = sessions()
        let tickets = (0...64).map { second in
            time.set(seconds: Double(second))
            return sessions.challenge().ticket
        }
        #expect(sessions.take(tickets[0]) == nil)
        #expect(tickets.dropFirst().allSatisfy { sessions.take($0) != nil })
    }

    @Test func aSessionEndsAfter30IdleMinutes12HoursOrWithItsPasskey() {
        let sessions = sessions()
        let (idle, session) = sessions.open(passkey.id, from: "100.64.0.9")
        time.set(minutes: 29)
        #expect(sessions.session(idle) == session)
        time.set(minutes: 59)
        #expect(sessions.session(idle) == nil && sessions.count == 0)

        let used = sessions.open(passkey.id, from: "100.64.0.9").cookie
        for minute in stride(from: 59, to: 59 + 12 * 60, by: 20) {
            time.set(minutes: Double(minute))
            #expect(sessions.session(used) != nil, "\(minute)")
        }
        time.set(minutes: Double(59 + 12 * 60))
        #expect(sessions.session(used) == nil)

        let removed = sessions.open(passkey.id, from: "100.64.0.9").cookie
        sessions.follow([], sequence: 2)
        #expect(sessions.session(removed) == nil)
        #expect(sessions.session("short") == nil && sessions.session(nil) == nil)
    }

    @Test func aSocketKeepsItsSessionPastTheIdleTimeAndEndsWithIt() {
        let sessions = sessions()
        let (cookie, session) = sessions.open(passkey.id, from: "100.64.0.9")
        let channel = EmbeddedChannel()
        let ended = Shared(0)
        #expect(session.hold(channel) { ended.withLock { $0 += 1 } })
        time.set(minutes: 60)
        sessions.sweep()
        #expect(sessions.session(cookie) == session)
        session.release(channel, at: time.now)
        time.set(minutes: 91)
        sessions.sweep()
        #expect(sessions.count == 0 && ended.withLock { $0 } == 0)

        let (_, other) = sessions.open(passkey.id, from: "100.64.0.9")
        #expect(other.hold(channel) { ended.withLock { $0 += 1 } })
        time.set(minutes: 91 + 12 * 60)
        sessions.sweep()
        #expect(ended.withLock { $0 } == 1)
        #expect(!other.hold(channel) {})
    }

    @Test func aFullTableOfSessionsDropsTheOneUsedLongestAgoButAViewsLast() {
        let sessions = sessions(.init(sessions: 3))
        let opened = (0..<3).map { second in
            time.set(seconds: Double(second))
            return sessions.open(passkey.id, from: "100.64.0.9")
        }
        #expect(opened[0].session.hold(EmbeddedChannel()) {})
        time.set(seconds: 10)
        let fourth = sessions.open(passkey.id, from: "100.64.0.9")
        #expect(sessions.session(opened[1].cookie) == nil)
        for cookie in [opened[0].cookie, opened[2].cookie, fourth.cookie] { #expect(sessions.session(cookie) != nil) }
        #expect(BrowserSessions.Limits().sessions == 256 && BrowserSessions.Limits().challenges == 64)
    }

    // osmatesd writes the trail from these, and a new one learns of the sessions it never saw.
    @Test func osmatesdHearsOfEachSession() async throws {
        let calls = FixedCalls()
        let sessions = BrowserSessions(service: calls, screens: FakeRemoteViewOpener()) { ViewSocket($0) }
        sessions.follow([passkey], sequence: 5)
        let session = sessions.open(passkey.id, from: "100.64.0.9").session
        sessions.follow([passkey], sequence: 6)
        sessions.follow([passkey], sequence: 1)
        sessions.end(session)
        sessions.end(session)
        let opened = DeviceCall.connected(session.id, passkey.id, address: "100.64.0.9")
        try await eventually { calls.calls.withLock { $0.count } == 3 }
        #expect(calls.calls.withLock { $0 } == [opened, opened, .disconnected(session.id)])
    }
}
