import Foundation
import OSMatesDomain

// The password of a machine's proxy, which only the Keychain keeps (ADR-0301).
extension MachineLibrary {
    static func proxyPasswordItem(of id: VirtualMachineID) -> String {
        "\(id.description).proxy-password"
    }

    // Refused without the password its username needs.
    func access(to proxy: NetworkProxy?, of machine: VirtualMachineID, name: String) throws -> ProxyAccess? {
        guard let proxy else { return nil }
        guard proxy.username != nil else { return ProxyAccess(proxy: proxy) }
        guard let password = try mapStorageErrors({ try secrets.secret(for: Self.proxyPasswordItem(of: machine)) })
        else { throw ServiceError.invalidSpecification(.networkProxy(.passwordGone(machine: name))) }
        return ProxyAccess(proxy: proxy, password: password)
    }

    // In the Keychain before config.json names its username, and out of it once config.json no longer does.
    func update(
        _ machine: MachineConfiguration, from before: MachineConfiguration, by change: MachineSettingChange
    ) async throws {
        let item = Self.proxyPasswordItem(of: machine.id)
        let proxy = machine.network?.proxy
        let saved =
            before.network?.proxy?.username == nil ? nil : try mapStorageErrors { try secrets.secret(for: item) }
        if case .proxy(_, let password) = change, let username = proxy?.username {
            if let password {
                try mapStorageErrors { try secrets.store(password, for: item) }
            } else if saved == nil || before.network?.proxy?.username != username {
                throw ServiceError.settingOutOfRange(.networkProxy(.needsPassword(username: username)))
            }
        }
        do {
            try await storing { try await store.update(machine) }
        } catch {
            if case .proxy(_, _?) = change {
                if let saved { try? secrets.store(saved, for: item) } else { try? secrets.removeSecret(for: item) }
            }
            throw error
        }
        if before.network?.proxy?.username != nil, proxy?.username == nil {
            try? secrets.removeSecret(for: item)
        }
    }

    func keepProxyPassword(of request: MachineRequest, for id: VirtualMachineID) throws {
        guard request.proxy?.username != nil, let password = request.proxyPassword else { return }
        try secrets.store(password, for: Self.proxyPasswordItem(of: id))
    }

    // Of a machine or a creation that goes, and what a delete left under an identifier that comes again.
    func removeSecrets(of id: VirtualMachineID) {
        for item in [id.description, Self.productKeyItem(of: id), Self.proxyPasswordItem(of: id)] {
            try? secrets.removeSecret(for: item)
        }
    }
}
