import OSMatesDomain
import OSMatesExpectations
import OSMatesRemote
import OSMatesTesting
import Synchronization
import Testing

@Suite(.timeLimit(.minutes(1))) struct ListenerPairTests {
    final class Listener: DeviceListening {
        let gate = FakeGate()
        let states = Mutex<[UInt64]>([])
        let closes = Mutex(0)

        func update(_ state: RemoteHelperState) async {
            try? await gate.pass()
            states.withLock { $0.append(state.sequence) }
        }

        func close() async {
            closes.withLock { $0 += 1 }
        }
    }

    // osmatesd starts a new network's machines once `update` returned.
    @Test(arguments: [0, 1]) func anUpdateEndsOnceBothListenersHaveTheState(_ slow: Int) async throws {
        let listeners = [Listener(), Listener()]
        let pair = ListenerPair(listeners[0], listeners[1])
        listeners[slow].gate.hold()
        let hasReturned = Mutex(false)
        async let updating: Void = {
            await pair.update(RemoteHelperState(sequence: 7, settings: RemoteSettings(network: true)))
            hasReturned.withLock { $0 = true }
        }()
        try await eventually(timeout: .seconds(10)) { listeners[slow].gate.waiting == 1 }
        #expect(!hasReturned.withLock { $0 })
        listeners[slow].gate.release()
        await updating
        #expect(listeners.allSatisfy { $0.states.withLock { $0 } == [7] })
    }

    @Test func closingClosesBoth() async {
        let listeners = [Listener(), Listener()]
        await ListenerPair(listeners[0], listeners[1]).close()
        #expect(listeners.allSatisfy { $0.closes.withLock { $0 } == 1 })
    }
}
