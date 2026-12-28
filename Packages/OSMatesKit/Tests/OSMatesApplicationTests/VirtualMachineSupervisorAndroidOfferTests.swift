import Foundation
import OSMatesDomain
import OSMatesTesting
import Testing

// ADR-0296 point 9: a spec file is no way around the switch.
extension VirtualMachineSupervisorTests {
    @Test(.enabled(if: !GuestOperatingSystem.offersAndroid)) func refusesASpecFileWithAndroidWhileItIsNotOffered()
        async throws
    {
        let supervisor = makeSupervisor()
        var spec = Fixtures.spec(name: "phone")
        spec.boot = .firmware(
            FirmwareBoot(
                code: URL(filePath: "/firmware/u-boot.bin"), variables: URL(filePath: "/machine/nvram.bin"),
                processor: .standard))
        spec.guestSystem = .android

        await #expect(
            throws: ServiceError.invalidInput("The spec file's guestSystem is not a system OSMates runs.")
        ) { _ = try await supervisor.start(spec) }
        #expect(launcher.launched.isEmpty)
    }
}
