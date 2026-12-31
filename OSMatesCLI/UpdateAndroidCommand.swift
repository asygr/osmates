import ArgumentParser
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesXPC

extension VirtualMachineCommand {
    struct UpdateAndroid: AsyncParsableCommand, JSONCommand {
        static let configuration = CommandConfiguration(
            commandName: "update-android",
            abstract: "Save a stopped Android machine, then replace its Android with a newer public build.",
            discussion: """
                OSMates checks the zip as it does for a new machine, saves the machine as a snapshot named "Before \
                Android <version>, build <number>", and replaces the system disk. Apps and data stay. An older \
                Android version, security patch or build is refused, as it may not open the machine's data. The \
                machine must be shut down first. To go back, revert to the snapshot.
                """)

        @Argument(help: MachineArgument.help, completion: .names(.machines))
        var machine: String

        @Argument(help: "The zip of a public Android build for Cuttlefish on arm64.", completion: .file())
        var file: String

        @OptionGroup var output: OutputOptions<MachineDetails>

        func run() async throws {
            let service = makeService()
            let media = try HandedFiles.open(URL(filePath: (file as NSString).expandingTildeInPath))
            let job = try await service.startJob(
                .updateAndroid(machine: machine, file: media.name), media: HandedSource(media))
            try? media.handle.close()
            guard case .machine(let updated) = try result(of: try await follow(job, in: service, quiet: output.json))
            else { return }
            if output.json {
                try output.printJSON(updated)
                return
            }
            if let image = updated.source?.android {
                print(
                    "Updated \(MachineNameArguments.named(updated)) to Android \(image.version), build "
                        + "\(image.build), security patch \(image.securityPatch).")
            }
        }
    }
}
