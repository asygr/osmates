import CryptoKit
import Foundation
import NIOCore
import NIOSSH
import OSMatesFakeMac
import OSMatesMobileTerminal

// An SSH server in the app with a few words of a shell, so that the demo's terminal goes the whole way a real one does.
public enum DemoShell {
    // `userName` is also who may sign in, with the key the Mac got.
    public static func host(name: String, userName: String = "osmates") -> FakeShell {
        let key = NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())
        return FakeShell(
            userName: userName, hostName: name, hostKeys: [String(openSSHPublicKey: key.publicKey)]
        ) { terminal, line in
            try? await serve(terminal, hostKey: key, hostName: name, userName: userName, admitting: line)
        }
    }

    private static func serve(
        _ terminal: FakeTerminal, hostKey: NIOSSHPrivateKey, hostName: String, userName: String, admitting line: String
    ) async throws {
        let admitted = try NIOSSHPublicKey(openSSHPublicKey: line)
        let bridge = try await ByteBridge { channel in
            channel.eventLoop.makeCompletedFuture {
                let configuration = SSHServerConfiguration(
                    hostKeys: [hostKey], userAuthDelegate: Doorkeeper(userName: userName, key: admitted))
                try channel.pipeline.syncOperations.addHandler(
                    NIOSSHHandler(role: .server(configuration), allocator: channel.allocator) { child, _ in
                        child.eventLoop.makeCompletedFuture {
                            try child.pipeline.syncOperations.addHandler(
                                DemoShellHandler(DemoSession(hostName: hostName, userName: userName)))
                        }
                    })
            }
        }
        defer { bridge.channel.close(promise: nil) }
        let received = Received(terminal.received)
        try await bridge.run {
            await received.next()
        } send: {
            terminal.send($0)
        }
    }

    // One reader, in turn.
    private final class Received: @unchecked Sendable {
        private let stream: AsyncStream<Data>
        init(_ stream: AsyncStream<Data>) { self.stream = stream }

        func next() async -> Data? {
            // The stream keeps its place.
            var iterator = stream.makeAsyncIterator()
            return await iterator.next()
        }
    }
}

private final class Doorkeeper: NIOSSHServerUserAuthenticationDelegate {
    let supportedAuthenticationMethods = NIOSSHAvailableUserAuthenticationMethods.publicKey
    private let userName: String
    private let key: NIOSSHPublicKey

    init(userName: String, key: NIOSSHPublicKey) { (self.userName, self.key) = (userName, key) }

    func requestReceived(
        request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>
    ) {
        guard request.username == userName, case .publicKey(let offered) = request.request, offered.publicKey == key
        else { return responsePromise.succeed(.failure) }
        responsePromise.succeed(.success)
    }
}

private final class DemoShellHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    typealias OutboundOut = SSHChannelData

    private var session: DemoSession

    init(_ session: DemoSession) { self.session = session }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case let event as SSHChannelRequestEvent.PseudoTerminalRequest:
            if event.wantReply { context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil) }
        case let event as SSHChannelRequestEvent.ShellRequest:
            if event.wantReply { context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil) }
            write(session.greeting, context)
        default: context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard case .byteBuffer(let buffer) = unwrapInboundIn(data).data else { return }
        write(session.take(String(buffer: buffer)), context)
        guard session.hasEnded else { return }
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExitStatus(exitStatus: 0), promise: nil)
        context.close(promise: nil)
    }

    private func write(_ text: String, _ context: ChannelHandlerContext) {
        guard !text.isEmpty else { return }
        let buffer = context.channel.allocator.buffer(string: text)
        context.writeAndFlush(
            wrapOutboundOut(SSHChannelData(type: .channel, data: .byteBuffer(buffer))), promise: nil)
    }
}

// What the person types, and what a machine would print to it.
struct DemoSession {
    var hostName: String
    var userName: String
    private(set) var hasEnded = false
    private var line = ""
    private var history: [String] = []
    private var place = 0
    private var escape = ""

    private static let files = [
        "Desktop": "", "Documents": "release-notes.md", "Downloads": "build.log  screenshot.png",
    ]

    init(hostName: String, userName: String) { (self.hostName, self.userName) = (hostName, userName) }

    private var prompt: String {
        "\u{1B}[1;32m\(userName)@\(hostName)\u{1B}[0m:\u{1B}[1;34m~\u{1B}[0m$ "
    }

    var greeting: String {
        "\u{1B}]0;\(userName)@\(hostName): ~\u{07}Welcome to Ubuntu 26.04.1 LTS (GNU/Linux aarch64)\r\n\r\n\(prompt)"
    }

    // Gives what goes to the screen.
    mutating func take(_ text: String) -> String {
        var output = ""
        for scalar in text.unicodeScalars where !hasEnded { output += take(scalar) }
        return output
    }

    private mutating func take(_ scalar: Unicode.Scalar) -> String {
        if !escape.isEmpty { return takeEscape(scalar) }
        switch scalar {
        case "\u{1B}":
            escape = "\u{1B}"
            return ""
        case "\r", "\n": return enter()
        case "\u{7F}", "\u{08}":
            guard !line.isEmpty else { return "\u{07}" }
            line.removeLast()
            return "\u{08} \u{08}"
        // Control-C, Control-D, Control-L, Control-U.
        case "\u{03}":
            line = ""
            return "^C\r\n\(prompt)"
        case "\u{04}":
            guard line.isEmpty else { return "" }
            hasEnded = true
            return "logout\r\n"
        case "\u{0C}": return "\u{1B}[H\u{1B}[2J\(prompt)\(line)"
        case "\u{15}": return replace(with: "")
        case "\t":
            let word = line.split(separator: " ", omittingEmptySubsequences: false).last.map(String.init) ?? ""
            guard !word.isEmpty, let whole = Self.files.keys.sorted().first(where: { $0.hasPrefix(word) }) else {
                return "\u{07}"
            }
            let rest = whole.dropFirst(word.count)
            line += rest
            return String(rest)
        case _ where scalar.properties.generalCategory == .control: return ""
        default:
            line.unicodeScalars.append(scalar)
            return String(Character(scalar))
        }
    }

    private mutating func takeEscape(_ scalar: Unicode.Scalar) -> String {
        escape.unicodeScalars.append(scalar)
        guard escape.unicodeScalars.count > 2, ("@"..."~").contains(scalar) else {
            if escape.unicodeScalars.count == 2, scalar != "[", scalar != "O" { escape = "" }
            return ""
        }
        defer { escape = "" }
        switch scalar {
        case "A" where place > 0:
            place -= 1
            return replace(with: history[place])
        case "B" where place < history.count:
            place += 1
            return replace(with: place < history.count ? history[place] : "")
        default: return ""
        }
    }

    private mutating func replace(with text: String) -> String {
        line = text
        return "\r\u{1B}[K\(prompt)\(line)"
    }

    private mutating func enter() -> String {
        let command = line.trimmingCharacters(in: .whitespaces)
        line = ""
        if !command.isEmpty, history.last != command { history.append(command) }
        place = history.count
        let answer = run(command)
        if hasEnded { return "\r\n\(answer)" }
        return "\r\n\(answer)\(prompt)"
    }

    private mutating func run(_ command: String) -> String {
        let words = command.split(separator: " ").map(String.init)
        let rest = words.dropFirst().joined(separator: " ")
        switch words.first {
        case nil: return ""
        case "help": return "clear  date  echo  exit  help  hostname  ls  pwd  uname  whoami\r\n"
        case "clear": return "\u{1B}[H\u{1B}[2J"
        case "date": return Date.now.formatted(.iso8601) + "\r\n"
        case "echo": return rest + "\r\n"
        case "hostname": return hostName + "\r\n"
        case "pwd": return "/home/\(userName)\r\n"
        case "whoami": return userName + "\r\n"
        case "uname": return rest.isEmpty ? "Linux\r\n" : "Linux \(hostName) 7.0.0-14-generic aarch64 GNU/Linux\r\n"
        case "ls" where rest.isEmpty:
            return Self.files.keys.sorted().map { "\u{1B}[1;34m\($0)\u{1B}[0m" }.joined(separator: "  ") + "\r\n"
        case "ls":
            guard let names = Self.files[rest] else {
                return "ls: cannot access '\(rest)': No such file or directory\r\n"
            }
            return names.isEmpty ? "" : names + "\r\n"
        case "exit", "logout":
            hasEnded = true
            return "logout\r\n"
        case let word?: return "\(word): command not found\r\n"
        }
    }
}
