import Foundation

// Why ssh reaches no machine by that name.
public indirect enum SSHFailure: Codable, Hashable, Sendable, Worded {
    case noAccount(user: String, machine: String)
    case fromSpecFile(String)
    case notRunning(String)
    case noAgent(String, FailureReason)
    case freeBSD(String, user: String)
    case android(String)
    case noServer(String)
    case serverStopped(String)
    case noHostKeys(String, GuestOperatingSystem)
    case stepFailed(Step, machine: String, CommandEnd, said: String)

    public enum Step: Codable, Hashable, Sendable {
        case addKey(user: String)
        case addAdministratorsKey
        case removeKey
        case labelFolder(String)
        case makeHostKeys
    }

    public enum CommandEnd: Codable, Hashable, Sendable {
        case timedOut
        case signal
        case exited(Int32)
    }

    public func description(in words: Wording) -> String {
        switch self {
        case .noAccount(let user, let machine):
            words("No account \(user) in \(machine).")
        case .fromSpecFile(let machine):
            words("\(machine) was started from a spec file; ssh reaches the library's machines only.")
        case .notRunning(let machine):
            words("\(machine) is not running; ssh reaches it once it is started.")
        case .noAgent(let machine, let reason):
            words(
                """
                OSMates sets up ssh to \(machine) through its guest agent, which does not answer: \
                \(words.clause(reason)).
                """)
        case .freeBSD(let machine, let user):
            words(
                """
                \(machine) runs FreeBSD, which has no OSMates guest agent to set up OSMates' ssh. Its account \(user) \
                takes the keys it was made with: run ssh \(user)@<address>, with the address after "bound to" in its \
                console log.
                """)
        case .android(let machine):
            words("\(machine) runs Android, which has no ssh server. Run commands in it with osmates vm exec.")
        case .noServer(let machine):
            words(
                """
                \(machine) has no OpenSSH Server, which OSMates does not install. Add it, and let its firewall rule \
                cover OSMates' network, with Microsoft's commands: in an administrator PowerShell in \(machine), \
                run: \(WindowsOpenSSH.installScript).
                """)
        case .serverStopped(let machine):
            words(
                """
                OpenSSH Server does not run in \(machine). Start it, and let its firewall rule cover OSMates' \
                network: in an administrator PowerShell in \(machine), run: \(WindowsOpenSSH.startAndCoverScript).
                """)
        case .noHostKeys(let machine, .linux):
            words("\(machine) has no SSH host keys. Install openssh-server in the guest with its package manager.")
        case .noHostKeys(let machine, .macOS), .noHostKeys(let machine, .android):
            words("\(machine) has no SSH host keys, and ssh-keygen -A made none.")
        case .noHostKeys(let machine, .freeBSD):
            words("\(machine) has no SSH host keys. Start sshd in the guest: service sshd onestart.")
        case .noHostKeys(let machine, .windows):
            words(
                """
                OpenSSH Server in \(machine) has made no host keys yet; restart it: in an administrator PowerShell \
                in \(machine), run: \(WindowsOpenSSH.restartScript).
                """)
        case .stepFailed:
            text(in: words).description
        }
    }

    // What the command said is the guest's (ADR-0102).
    public func text(in words: Wording) -> HostText {
        guard case .stepFailed(let step, let machine, let end, let said) = self else {
            return HostText(host: description(in: words))
        }
        let ended = Self.ended(end, said: said, in: words).quoted
        return switch step {
        case .addKey(let user):
            words.text(
                "The guest agent could not add OSMates' key to \(user)'s authorized_keys in \(machine): \(ended)")
        case .addAdministratorsKey:
            words.text(
                """
                The guest agent could not add OSMates' key to administrators_authorized_keys in \(machine): \(ended)
                """)
        case .removeKey:
            words.text("The guest agent could not take a device's key out of authorized_keys in \(machine): \(ended)")
        case .labelFolder(let folder):
            words.text("The guest agent could not label \(folder) for SELinux in \(machine): \(ended)")
        case .makeHostKeys:
            words.text("The guest agent could not make the guest's SSH host keys in \(machine): \(ended)")
        }
    }

    private static func ended(_ end: CommandEnd, said: String, in words: Wording) -> HostText {
        switch end {
        case .timedOut where said.isEmpty: words.text("the command timed out.")
        case .timedOut: words.text("the command timed out: \(words.guest(said))")
        case .signal where said.isEmpty: words.text("the command exited with a signal.")
        case .signal: words.text("the command exited with a signal: \(words.guest(said))")
        case .exited(let code) where said.isEmpty: words.text("the command exited with \(String(code)).")
        case .exited(let code): words.text("the command exited with \(String(code)): \(words.guest(said))")
        }
    }
}
