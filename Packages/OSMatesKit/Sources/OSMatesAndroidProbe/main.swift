// The Android probe boots an Android image for virtual machines on the engine and takes commands while it runs. Test
// support: it imports the engine for testing, so it builds in Debug only, and needs the hypervisor entitlement.
//
// Usage: osmates-android-probe prepare <images> <host package> <machine> [density=N] [boot.<property>=<value>]
//        osmates-android-probe configure <host package> <machine> [density=N] [boot.<property>=<value>]
//        osmates-android-probe replace-system <images> <machine>
//        osmates-android-probe run <machine> <logs> [restore] [display=WxH] [network=shared|hostOnly]
//            [open-bridge-port] [microphone] [camera]
//        osmates-android-probe create <zip> <u-boot.bin> <library> <name>
//        osmates-android-probe update-android <zip> <library> <name> [recorded-build=N]
//        osmates-android-probe revert <library> <name> [snapshot]
//        osmates-android-probe clone <library> <name> <copy>
// `prepare` writes a new machine folder: the bootloader's flash and the three disks; `configure` writes the machine's
// own disk again. `run` prints what happens and reads commands, one a line, from <logs>/commands:
//        shot <name> | tap <x> <y> | swipe <x> <y> <x> <y> | type <text> | key <name> | shell <command> |
//        install <apk> | port <vsock port> | forward <TCP port> | bridge <socket> | location off |
//        location <latitude> <longitude> | camera on|off | microphone on|off | agent on|off | media | hold | go | stats | suspend | stop
// `microphone` and `camera` give the guest a test tone and a test picture, never the Mac's own.
// `bridge` lets another program reach adbd at a Unix socket, as AndroidGuestLiveTests do.
import Darwin
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesHypervisor
import OSMatesImages

// The reader's child, as osmatesd runs itself for it (ADR-0298).
if CommandLine.arguments.dropFirst().first == AndroidImageReader.argument {
    exit(AndroidImageReader.answer(Array(CommandLine.arguments.dropFirst(2))))
}
setvbuf(stdout, nil, _IOLBF, 0)
do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    let counts = [
        "prepare": 4, "configure": 3, "replace-system": 3, "run": 3, "create": 5, "update-android": 4, "clone": 4,
        "revert": 3,
    ]
    guard let command = arguments.first, let count = counts[command], arguments.count >= count else {
        throw ProbeError.usage(
            "prepare | configure | replace-system | run | create | update-android | clone; main.swift says with what")
    }
    let paths = arguments[1..<count].map { URL(filePath: $0) }
    if command == "revert" {
        try await LibraryTrial(folder: paths[0]).revert(arguments[2], to: arguments.dropFirst(3).first)
        exit(0)
    }
    let options = try ProbeOptions(arguments[count...])
    switch command {
    case "prepare": try MachineFolder(url: paths[2]).prepare(images: paths[0], hostPackage: paths[1], options: options)
    case "configure": try MachineFolder(url: paths[1]).configure(hostPackage: paths[0], options: options)
    case "replace-system": try MachineFolder(url: paths[1]).replaceSystem(images: paths[0])
    case "create":
        try await LibraryTrial(folder: paths[2], bootloader: paths[1]).create(arguments[4], from: paths[0])
    case "update-android":
        try await LibraryTrial(folder: paths[1]).update(
            arguments[3], from: paths[0], recordedBuild: options.recordedBuild)
    case "clone": try await LibraryTrial(folder: paths[0]).clone(arguments[2], as: arguments[3])
    default:
        try await AndroidRun(folder: MachineFolder(url: paths[0]), logs: paths[1], options: options).run(
            restoring: options.restores)
    }
} catch {
    print("failed: \(error)")
    exit(1)
}
