import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesPresentation
import OSMatesTesting
import Testing

// The zip is checked when it is chosen or dropped, and a refusal is under its row (ADR-0298).
extension MachineCreatorModelTests {
    private func androidModel() async throws -> MachineCreatorModel {
        let model = try await makeModel(offersAndroid: true)
        try choose(MachineTemplate.androidID, in: model)
        return model
    }

    private func zip() throws -> HandedFile { try FakeHandedFiles.make(Data("zip".utf8), named: "phone.zip") }

    @Test func takesAnAndroidZipAndAsksForNothingElse() async throws {
        let model = try await androidModel()
        #expect(model.formFileKind == .androidImage && model.offersAndroidBuilds && !model.offersWindowsDownload)
        #expect(!model.takesPassword && !model.asksPassword && !model.canCreate)

        await model.chooseFile(try zip())

        #expect(model.fileInfo?.android == FakeImageProvider.androidImage && !model.offersAndroidBuilds)
        let request = try #require(model.request)
        #expect(request.image == MachineTemplate.androidID && request.installationFileName == "phone.zip")
        #expect(request.user == nil && request.password == nil && request.authorizedKeys.isEmpty)
        #expect(request.shares == nil && request.locale == nil)
        try await observing { model.canCreate }
    }

    @Test func theAppOffersNoAndroidYet() async throws {
        let model = try await makeModel()
        #expect(!model.choices.contains { $0.template.system == .android })
        #expect(!model.openedKinds.contains(.androidImage))
    }

    @Test func aRefusedAndroidZipSaysWhyUnderItsRow() async throws {
        await images.setAndroid(failure: .changed(.super))
        let model = try await androidModel()

        await model.chooseFile(try zip())

        #expect(model.installationFile == nil && model.failure == nil && !model.canCreate)
        #expect(model.fileRowRefusal?.actions == [.openPage(.androidBuilds)])
    }

    @Test func aZipDroppedOnTheListOpensAndroid() async throws {
        let model = try await makeModel(offersAndroid: true)
        #expect(model.openedKinds.contains(.androidImage))
        await model.open(OpenedFile(name: "phone.zip", content: .installationFile(try zip(), .androidImage)))
        #expect(model.template?.id == MachineTemplate.androidID && model.installationFile?.name == "phone.zip")
    }
}
