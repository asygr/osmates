import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// osmatesd reads the file through the descriptor the app hands it (ADR-0047, ADR-0090, ADR-0115).
struct InstallationFileRows: View {
    @Bindable var creator: MachineCreatorModel
    let host: CreatorHost
    let kind: InstallationFileKind
    @Binding var choosesFile: Bool

    var body: some View {
        if kind == .diskImage {
            Picker(selection: $creator.imageInput) {
                Text("File", bundle: .module).tag(MachineCreatorModel.ImageInput.file)
                Text("URL", bundle: .module).tag(MachineCreatorModel.ImageInput.url)
            } label: {
                Text("Source", bundle: .module)
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .accessibilityIdentifier("creator.imageInput")
        }
        if kind == .diskImage, creator.imageInput == .url {
            ImageURLRows(creator: creator)
        } else {
            fileRow
        }
    }

    private var fileRow: some View {
        LabeledContent {
            ValueStack {
                HStack(spacing: 12) {
                    if let file = creator.installationFile {
                        Text(verbatim: file.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Button {
                        choosesFile = true
                    } label: {
                        Text("Choose…", bundle: .module)
                    }
                    .disabled(creator.isInspecting)
                    .accessibilityIdentifier("creator.chooseFile")
                    if creator.offersWindowsDownload {
                        Link(destination: OSMatesLink.windowsArm64Download.url) {
                            Text("Download from Microsoft", bundle: .module)
                        }
                        .accessibilityIdentifier("creator.downloadWindows")
                    }
                    if creator.offersAndroidBuilds {
                        Link(destination: OSMatesLink.androidBuilds.url) {
                            Text("Public Android Builds", bundle: .module)
                        }
                        .accessibilityIdentifier("creator.androidBuilds")
                    }
                }
                if creator.isInspecting {
                    ProgressView {
                        kind == .diskImage
                            ? Text("Checking the image…", bundle: .module) : Text("Checking the file…", bundle: .module)
                    }
                    .controlSize(.small)
                } else if let info = fileInfo {
                    FormDetail(info)
                        .accessibilityIdentifier("creator.fileInfo")
                }
                if let problem = creator.imageProblem {
                    ProblemLabel(problem.description(in: .app), severity: .error)
                }
                if let refusal = creator.fileRowRefusal {
                    ExplanationView(refusal)
                        .accessibilityIdentifier("creator.fileRowRefusal")
                }
                // The row without a file and Create, which is off, already say one is needed.
                ProblemLabels(
                    (creator.problems(for: .installationFile) + creator.problems(for: .image))
                        .filter { $0.reason != .installationFileRequired && $0.reason != .discRequired })
            }
        } label: {
            kind == .diskImage ? Text("Disk Image", bundle: .module) : Text("Installation File", bundle: .module)
        }
        .dropDestination(for: URL.self) { urls, _ in
            host.tookDrop(urls, "creator.fileRow")
            guard let url = urls.first(where: \.isFileURL) else { return }
            // A machine's folder is no installation file, and is not walked to be refused.
            let opened = host.opened(url, [kind])
            Task { await creator.chooseFile(opened) }
        }
        .dropConfiguration { _ in .oneFile }
        // A row's identifier would otherwise replace its Choose button's (ADR-0047 point 16).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("creator.fileRow")
    }

    private var fileInfo: String? {
        if let image = creator.imageInfo { return CreatorWords.diskImage(image) }
        guard let info = creator.fileInfo else { return nil }
        if let media = info.windows?.media { return CreatorWords.windowsMedia(media, size: info.size) }
        if info.windows != nil { return nil }
        if let image = info.android { return CreatorWords.androidImage(image) }
        if creator.template?.needsDisc == true {
            return creator.copiesDisc ? CreatorWords.copiedIn(info.size) : CreatorWords.readInPlace(info.size)
        }
        return CreatorWords.copiedFirst(info.size, restoreImage: kind == .ipsw)
    }
}

// An https URL osmatesd downloads and checks against the checksum before it makes the machine; it offers a checksum
// file it finds beside the image, which the person checks is the vendor's (ADR-0090).
private struct ImageURLRows: View {
    @Bindable var creator: MachineCreatorModel

    var body: some View {
        TextField(text: $creator.imageURL, prompt: Text(verbatim: "https://")) {
            Text("URL", bundle: .module)
        }
        .accessibilityIdentifier("creator.imageURL")
        TextField(
            text: $creator.checksum,
            prompt: Text("sha256:… or the URL of the checksum file", bundle: .module)
        ) {
            Text("Checksum", bundle: .module)
        }
        .accessibilityIdentifier("creator.checksum")
        if let offer = creator.checksumOffer {
            LabeledContent {
                Button {
                    creator.useOfferedChecksum()
                } label: {
                    Text("Use Checksum File", bundle: .module)
                }
                .accessibilityIdentifier("creator.useChecksum")
            } label: {
                Text("Found “\(offer.lastPathComponent)” beside the image", bundle: .module)
                Text("Check that it is the vendor’s.", bundle: .module)
                    .foregroundStyle(.primary)
            }
        }
        LabeledContent {
            ValueStack {
                FormDetail(
                    String(
                        localized:
                            "OSMates downloads the image and checks it against the checksum before it makes the machine.",
                        bundle: .module))
                ProblemLabels(creator.problems(for: .installationFile) + creator.problems(for: .image))
            }
        } label: {
            EmptyView()
        }
    }
}
