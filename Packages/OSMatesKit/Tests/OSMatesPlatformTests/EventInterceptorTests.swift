import AppKit
import OSMatesPlatform
import Testing

// A key the machine window routed to the guest stops there: AppKit gets nil for it, not the key again (ADR-0048).
@MainActor @Suite struct EventInterceptorTests {
    final class Owner {
        var seen: [NSEvent] = []
        var takes = true
        var took: () -> Void = {}
    }

    let interceptors = EventInterceptors()

    func key(_ type: NSEvent.EventType = .keyDown) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
                characters: "q", charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12))
    }

    func interceptor(_ owner: Owner) -> EventInterceptor {
        EventInterceptor(matching: [.keyDown], owner: owner, in: interceptors) { owner, event in
            owner.seen.append(event)
            owner.took()
            return owner.takes ? nil : event
        }
    }

    @Test func anEventItsOwnerTookGoesNoFurther() throws {
        let first = Owner()
        let second = Owner()
        let held = [interceptor(first), interceptor(second)]
        let event = try key()

        #expect(interceptors.answer(event) == nil)
        #expect(first.seen == [event])
        #expect(second.seen.isEmpty)
        withExtendedLifetime(held) {}
    }

    @Test func anEventItsOwnerHandsBackGoesOn() throws {
        let first = Owner()
        first.takes = false
        let second = Owner()
        second.takes = false
        let held = [interceptor(first), interceptor(second)]
        let event = try key()

        #expect(interceptors.answer(event) === event)
        #expect(second.seen == [event])
        withExtendedLifetime(held) {}
    }

    @Test func anEventOutsideItsMaskIsNotItsOwners() throws {
        let owner = Owner()
        let held = interceptor(owner)
        let event = try key(.keyUp)

        #expect(interceptors.answer(event) === event)
        #expect(owner.seen.isEmpty)
        withExtendedLifetime(held) {}
    }

    @Test func anEventAfterItsOwnerWentGoesOn() throws {
        var owner: Owner? = Owner()
        let held = try #require(owner.map(interceptor))
        owner = nil
        let event = try key()

        #expect(interceptors.answer(event) === event)
        withExtendedLifetime(held) {}
    }

    @Test func oneRemovedByAnEarlierOneIsNotAsked() throws {
        let first = Owner()
        first.takes = false
        let second = Owner()
        let held = interceptor(first)
        let removed = interceptor(second)
        first.took = { removed.remove() }
        let event = try key()

        #expect(interceptors.answer(event) === event)
        #expect(second.seen.isEmpty)
        withExtendedLifetime(held) {}
    }
}
