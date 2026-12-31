import Darwin
import Foundation
import OSMatesApplication
import Security

// Starting a program of the app's that macOS confines by its own signature (ADR-0254, ADR-0300).
enum ConfinedProgram {
    // macOS starts one without the entitlements unconfined.
    static func claims(_ program: URL, _ entitlements: [String]) -> Bool {
        var code: SecStaticCode?
        var information: CFDictionary?
        guard SecStaticCodeCreateWithPath(program as CFURL, [], &code) == errSecSuccess, let code,
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
                == errSecSuccess,
            let claimed = (information as? [CFString: Any])?[kSecCodeInfoEntitlementsDict] as? [String: Any]
        else { return false }
        return entitlements.allSatisfy { claimed[$0] as? Bool == true }
    }

    // In a process group of its own, with nothing of the caller's but `descriptors`, by their number in the program.
    static func spawn(
        _ program: URL, _ arguments: [String], environment: [String: String], descriptors: [Int32: Int32]
    ) throws(POSIXError) -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for (standard, mode) in [(STDIN_FILENO, O_RDONLY), (STDOUT_FILENO, O_WRONLY), (STDERR_FILENO, O_WRONLY)]
        where descriptors[standard] == nil {
            posix_spawn_file_actions_addopen(&actions, standard, "/dev/null", mode, 0)
        }
        for (number, descriptor) in descriptors {
            if number == descriptor {
                posix_spawn_file_actions_addinherit_np(&actions, descriptor)
            } else {
                posix_spawn_file_actions_adddup2(&actions, descriptor, number)
            }
        }
        posix_spawn_file_actions_addchdir(&actions, "/")
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(
            &attributes,
            Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var everySignal = sigset_t()
        sigfillset(&everySignal)
        posix_spawnattr_setsigdefault(&attributes, &everySignal)
        var noSignal = sigset_t()
        sigemptyset(&noSignal)
        posix_spawnattr_setsigmask(&attributes, &noSignal)
        let environment = environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        var pid: pid_t = 0
        let result = withCStrings([program.path] + arguments) { argv in
            withCStrings(environment) { envp in
                posix_spawn(&pid, program.path, &actions, &attributes, argv, envp)
            }
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
        return pid
    }

    // The first of what it wrote to `errors`, where a crash names its cause, follows its status.
    static func reap(
        _ process: pid_t, errors: FileHandle? = nil, exited: @escaping @Sendable (_ status: String) -> Void
    ) {
        let written = errors.map { errors in
            let written = PipeDrain(keeping: 1000)
            written.start(errors)
            return written
        }
        Thread.detachNewThread {
            var status: Int32 = 0
            while waitpid(process, &status, 0) < 0 {
                guard errno == EINTR else { return }
            }
            let ended = describe(status)
            guard let written else { return exited(ended) }
            Task {
                let words = String(decoding: await written.data(), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                exited(words.isEmpty ? ended : "\(ended): \(words)")
            }
        }
    }

    static func describe(_ status: Int32) -> String {
        let signal = status & 0x7F
        return signal == 0 ? "status \((status >> 8) & 0xFF)" : "signal \(signal)"
    }
}

// The strings as a NULL-terminated array of C strings for the length of `body`.
private func withCStrings<T>(_ strings: [String], _ body: ([UnsafeMutablePointer<CChar>?]) -> T) -> T {
    let pointers = strings.map { strdup($0) } + [nil]
    defer {
        for pointer in pointers {
            free(pointer)
        }
    }
    return body(pointers)
}
