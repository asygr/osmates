import Foundation
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

// Tries every address at once and takes the first that says hello over the right key.
struct MacRace: Sendable {
    static let apiVersion = 1
    static let helloTimeout = Duration.seconds(8)

    struct Winner: Sendable {
        var client: Client
        var session: PinnedSession
        var address: MacAddress
    }

    var identity: TLSIdentity
    var agent: UserAgent
    // Nil while pairing, when the Mac's ID isn't known and nothing asks for a confirmation.
    var confirmation: ConfirmationMiddleware?
    var localNetwork = LocalNetworkCheck()

    func first(of addresses: [MacAddress], pin: KeyPin?) async throws(MacFailure) -> Winner {
        let result = await withTaskGroup(of: Result<Winner, MacFailure>.self) { group in
            for address in addresses {
                group.addTask {
                    let found = await NameResolver.resolve(address)
                    // Its own group: a name can stand for several addresses, and some don't answer.
                    let first = await race(found.map { found in { await hello(at: found, pin: pin) } })
                    // The name outlives the address it stands for today.
                    return first.map { Winner(client: $0.client, session: $0.session, address: address) }
                }
            }
            return await Self.best(of: &group)
        }
        switch result {
        case .success(let winner): return winner
        case .failure(let failure):
            guard failure == .unreachable || failure == .noNetwork,
                await localNetwork.isDenied(for: addresses.filter { !$0.kind.isVPN })
            else { throw failure }
            throw .localNetworkDenied
        }
    }

    private func race(_ tries: [@Sendable () async -> Result<Winner, MacFailure>]) async -> Result<Winner, MacFailure> {
        await withTaskGroup(of: Result<Winner, MacFailure>.self) { group in
            for attempt in tries { group.addTask(operation: attempt) }
            return await Self.best(of: &group)
        }
    }

    private static func best(
        of group: inout TaskGroup<Result<Winner, MacFailure>>
    ) async -> Result<Winner, MacFailure> {
        var best = Result<Winner, MacFailure>.failure(.unreachable)
        for await result in group {
            switch (result, best) {
            case (.success, .failure):
                best = result
                group.cancelAll()
            case (.success(let late), .success): late.session.close()
            case (.failure(let new), .failure(let old)): if new.weight > old.weight { best = result }
            case (.failure, .success): break
            }
        }
        return best
    }

    private func hello(at address: MacAddress, pin: KeyPin?) async -> Result<Winner, MacFailure> {
        let session = PinnedSession(identity: identity, pin: pin)
        do throws(MacFailure) {
            let client = try Client(session, at: address, agent: agent, confirmation: confirmation)
            let hello = try await answer(of: client, session)
            guard hello.apiVersions.contains(Self.apiVersion) else {
                throw hello.apiVersions.contains { $0 > Self.apiVersion } ? .appTooOld : .macTooOld
            }
            return .success(Winner(client: client, session: session, address: address))
        } catch {
            session.close()
            return .failure(error)
        }
    }

    private func answer(of client: Client, _ session: PinnedSession) async throws(MacFailure) -> Schemas.Hello {
        do {
            return try await RemoteFailure.catching {
                try await withThrowingTaskGroup(of: Schemas.Hello.self) { group in
                    group.addTask { try await client.getHello().ok.body.json }
                    group.addTask {
                        try await Task.sleep(for: Self.helloTimeout)
                        throw URLError(.timedOut)
                    }
                    defer { group.cancelAll() }
                    guard let hello = try await group.next() else { throw URLError(.timedOut) }
                    return hello
                }
            }
        } catch {
            throw MacFailure(error, on: session)
        }
    }
}
