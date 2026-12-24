import Foundation
import OSMatesMobileDomain
import Synchronization

// App Transport Security lets an IP address through and only some names, so names are looked up first.
enum NameResolver {
    // Itself for an IP address, and nothing for a name that isn't found.
    static func resolve(_ address: MacAddress) async -> [MacAddress] {
        let waiter = Mutex<CheckedContinuation<[MacAddress], Never>?>(nil)
        @Sendable func finish(_ found: [MacAddress]) {
            waiter.withLock { waiter in
                defer { waiter = nil }
                return waiter
            }?.resume(returning: found)
        }
        // getaddrinfo can't be stopped, so a cancelled caller goes on without it.
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiter.withLock { $0 = continuation }
                guard !Task.isCancelled else { return finish([]) }
                DispatchQueue.global(qos: .userInitiated).async {
                    finish(lookUp(address.host).map { MacAddress(host: $0, port: address.port, kind: address.kind) })
                }
            }
        } onCancel: {
            finish([])
        }
    }

    private static func lookUp(_ name: String) -> [String] {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &list) == 0, let list else { return [] }
        defer { freeaddrinfo(list) }
        var found: [String] = []
        for entry in sequence(first: list, next: { $0.pointee.ai_next }) {
            let info = entry.pointee
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard
                getnameinfo(
                    info.ai_addr, info.ai_addrlen, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            let address = String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            // A link-local address needs its interface, which a URL can't carry.
            if !address.contains("%"), !found.contains(address) { found.append(address) }
        }
        return found
    }
}
