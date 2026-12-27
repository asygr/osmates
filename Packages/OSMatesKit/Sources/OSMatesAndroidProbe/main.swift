// The Android probe boots an Android image for virtual machines on the engine and takes commands while it runs. Test
// support: it imports the engine for testing, so it builds in Debug only, and needs the hypervisor entitlement.
//
// Usage: osmates-android-probe prepare <images> <host package> <machine>
//        osmates-android-probe run <machine> <logs> [restore]
// `prepare` writes a new machine folder: the bootloader's flash and the two disks. `run` prints what happens and reads
// commands, one a line, from <logs>/commands:
//        shot <name> | tap <x> <y> | shell <command> | install <apk> | port <vsock port> | hold | go | stats |
//        suspend | stop
import Darwin
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesHypervisor

setvbuf(stdout, nil, _IOLBF, 0)
do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    switch (arguments.first, arguments.count) {
    case ("prepare", 4):
        try MachineFolder(url: URL(filePath: arguments[3])).prepare(
            images: URL(filePath: arguments[1]), hostPackage: URL(filePath: arguments[2]))
    case ("run", 3), ("run", 4):
        let run = try AndroidRun(
            folder: MachineFolder(url: URL(filePath: arguments[1])), logs: URL(filePath: arguments[2]))
        try await run.run(restoring: arguments.count == 4)
    default:
        throw ProbeError.usage("prepare <images> <host package> <machine> | run <machine> <logs> [restore]")
    }
} catch {
    print("failed: \(error)")
    exit(1)
}
