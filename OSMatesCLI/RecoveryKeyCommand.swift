import ArgumentParser
import Foundation
import OSMatesDomain
import OSMatesXPC

// This Mac's own recovery key, of which osmatesd keeps only the public halves (ADR-0260 point 15).
struct RecoveryKeyCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "recovery-key",
        abstract: "Make the recovery key that lets another Mac start this Mac's Windows machines.",
        discussion: """
            A Windows machine's TPM keeps its state sealed with a key of the machine's own, which only this Mac and \
            the recovery key open. A machine copied or restored to another Mac starts there once \
            `osmates vm authorize <machine> --recovery-key` is given the key.
            """,
        subcommands: [Create.self]
    )

    struct Create: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Make this Mac's recovery key and show it once.",
            discussion: """
                Write the key down and keep it off this Mac, where you keep passwords: OSMates keeps no copy of it. \
                Every machine's key protector on this Mac is sealed again to it, and the next machines are sealed \
                to it as they are made.

                A new key replaces the one this Mac had, which then opens no key protector sealed again here. \
                --replace says you mean that.
                """)

        @Flag(help: "Replace the recovery key this Mac has.")
        var replace = false

        func run() async throws {
            let service = makeService()
            if !replace {
                switch try await service.status().recoveryKey?.made {
                case false?: break
                case true?:
                    throw ValidationError(
                        "This Mac has a recovery key. A new one replaces it: run `osmates recovery-key create --replace`."
                    )
                case nil:
                    throw ValidationError(
                        "osmatesd can't tell whether this Mac has a recovery key, as when its keychain is locked. A "
                            + "new one replaces any it has: run `osmates recovery-key create --replace`.")
                }
            }
            let secret = RecoveryKey.makeSecret()
            guard let key = RecoveryKey(secret) else { throw ValidationError("The recovery key could not be made.") }
            // Shown before osmatesd keeps it, so that no key is kept that the person never saw.
            print(
                """
                This Mac's recovery key:

                    \(RecoveryKey.text(of: secret))

                OSMates shows it this once. Keep it off this Mac, where you keep passwords.
                """)
            let resealing: RecoveryKeyResealing
            do {
                resealing = try await service.createRecoveryKey(RecoveryRecipient(key))
            } catch {
                printError(
                    "osmatesd may have kept this key and sealed some machines to it. Keep it until "
                        + "`osmates recovery-key create --replace` makes another.")
                throw error
            }
            print("Key protectors sealed again to it: \(resealing.resealed).")
            if !resealing.notResealed.isEmpty {
                printError(
                    "The key protector of \(resealing.notResealed.joined(separator: ", ")) keeps the recovery key it "
                        + "had: this Mac couldn't open or write it.")
            }
        }
    }
}
