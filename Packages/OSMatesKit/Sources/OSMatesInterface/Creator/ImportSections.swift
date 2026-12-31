import AppKit
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// From Another App (ADR-0117, ADR-0147).
struct ImportRows: View {
    let creator: MachineCreatorModel
    let host: CreatorHost

    var body: some View {
        LabeledContent {
            ValueStack {
                HStack(spacing: 12) {
                    if let location = creator.importLocation {
                        Label {
                            Text(verbatim: location.lastPathComponent)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } icon: {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: location.path(percentEncoded: false)))
                                .accessibilityHidden(true)
                        }
                    }
                    Button {
                        host.chooseMachine(open)
                    } label: {
                        Text("Choose…", bundle: .module)
                    }
                    .disabled(creator.isInspecting)
                    .accessibilityIdentifier("creator.import.choose")
                }
                if creator.isInspecting {
                    ProgressView {
                        Text("Reading the machine…", bundle: .module)
                    }
                    .controlSize(.small)
                } else if let survey = creator.importSurvey {
                    FormDetail(survey.sourceLine(in: .app))
                        .accessibilityIdentifier("creator.import.survey")
                    if creator.offersDiskImage {
                        FormDetail(
                            String(
                                localized: "Or set it up anew with cloud-init, as a Linux disk image is.",
                                bundle: .module))
                        Button {
                            Task { await creator.useAsDiskImage() }
                        } label: {
                            Text("Use as Disk Image…", bundle: .module)
                        }
                        .accessibilityIdentifier("creator.import.useAsDiskImage")
                    }
                } else if let refusal = creator.importRefusal {
                    ExplanationView(refusal)
                        .accessibilityIdentifier("creator.import.refusal")
                } else {
                    FormDetail(
                        String(
                            localized:
                                "A .pvm, .vmwarevm or .utm machine, another app’s machine folder, or one of its disk files.",
                            bundle: .module))
                }
            }
        } label: {
            Text("Machine", bundle: .module)
        }
        // Takes the drop before the library's, as the panel takes any folder or file (ADR-0117, ADR-0122).
        .dropDestination(for: URL.self) { urls, _ in
            host.tookDrop(urls, "creator.import.source")
            if let url = urls.first(where: \.isFileURL) {
                open(url)
            }
        }
        .dropConfiguration { _ in .oneFile }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("creator.import.source")
    }

    // The library keeps where the source was, for a resume (ADR-0117).
    private func open(_ url: URL) {
        let opened = host.opened(url, [.machine])
        Task { await creator.open(opened) }
    }
}

struct ImportAccountSection: View {
    @Bindable var creator: MachineCreatorModel
    let system: GuestOperatingSystem

    var body: some View {
        Section {
            if system != .windows {
                TextField(text: $creator.user, prompt: Text("The first one that signs in", bundle: .module)) {
                    Text("User Name", bundle: .module)
                }
                .accessibilityIdentifier("creator.user")
                // POSIX's portable name, which an existing account has, not the one cloud-init makes.
                if !creator.problems(for: .user).isEmpty {
                    ProblemLabel(
                        String(
                            localized:
                                "Use 1 to 32 letters, digits, dots, underscores and hyphens, not starting with a hyphen.",
                            bundle: .module),
                        severity: .error)
                }
            }
            if system != .linux {
                PasswordFields(creator: creator, contentType: .password)
                Text("Optional. OSMates keeps it in your Keychain, and types it to sign in.", bundle: .module)
            }
        } header: {
            Text("Account", bundle: .module)
        }
    }
}

// What to do in the old machine first, and what an import leaves there.
struct ImportNotes: View {
    let creator: MachineCreatorModel
    let host: CreatorHost

    var body: some View {
        if creator.importSurvey?.preparationSteps.isEmpty != true {
            PageSection(String(localized: "Prepare the Old Machine", bundle: .module)) {
                if let survey = creator.importSurvey {
                    ForEach(Array(survey.preparationSteps(in: .app).enumerated()), id: \.offset) { index, step in
                        line("\(index + 1). \(step)")
                    }
                } else {
                    line(
                        String(
                            localized:
                                "A Windows or Linux machine is best prepared in its app first. Choose the machine to see its steps.",
                            bundle: .module))
                }
                ForEach(creator.importPreparationNotes, id: \.self) { note in
                    switch note {
                    case .controller, .unknownController, .initramfs:
                        ProblemLabel(note.text(in: .app), severity: .warning)
                            .accessibilityIdentifier("creator.import.controller")
                    case .bitLocker:
                        Notice(symbol: "lock.fill", text: note.text(in: .app), identifier: "creator.import.bitLocker")
                    }
                }
                if creator.importSurvey?.system == .windows {
                    line(ImportSurvey.helloOnlyText(in: .app))
                }
                line(String(localized: "The OSMATES disc holds OSMates’ agent and the preparation.", bundle: .module))
                Button {
                    host.savePreparationDisc()
                } label: {
                    Text("Save Preparation Disc…", bundle: .module)
                }
                .controlSize(.large)
                .disabled(creator.isSavingDisc)
                .accessibilityIdentifier("creator.import.saveDisc")
            }
        }
        if let survey = creator.importSurvey, !survey.leftBehindLines(in: .app).isEmpty {
            PageSection(String(localized: "What Stays Behind", bundle: .module)) {
                ForEach(survey.leftBehindLines(in: .app), id: \.self) { text in
                    line(text)
                        .accessibilityIdentifier("creator.import.staysBehind")
                }
            }
        }
    }

    private func line(_ text: String) -> some View {
        Text(verbatim: text)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct IdentitySection: View {
    @Bindable var creator: MachineCreatorModel
    let survey: ImportSurvey

    var body: some View {
        Section {
            Picker(selection: $creator.identityChoice) {
                keepTitle.tag(MachineCreatorModel.IdentityChoice.keep)
                Text("New Identity", bundle: .module).tag(MachineCreatorModel.IdentityChoice.new)
            } label: {
                Text("Identity", bundle: .module)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .accessibilityIdentifier("creator.import.identity")
            if survey.system == .windows, creator.identityChoice == .keep {
                if let uuid = survey.systemUUID {
                    ReadableRow(Text("System UUID", bundle: .module)) {
                        Text(verbatim: uuid.uuidString)
                    }
                    .textSelection(.enabled)
                    .accessibilityIdentifier("creator.import.uuid")
                } else {
                    TextField(
                        text: $creator.pastedUUID,
                        prompt: Text(verbatim: "B6D43842-9000-753E-9406-B310EAFA2B1E")
                    ) {
                        Text("System UUID", bundle: .module)
                    }
                    .accessibilityIdentifier("creator.import.pastedUUID")
                }
            }
            ProblemLabels(creator.problems(for: .identity))
        } header: {
            Text("Identity", bundle: .module)
        } footer: {
            footer
                .foregroundStyle(.primary)
                .accessibilityIdentifier("creator.import.identityNote")
        }
    }

    private var keepTitle: Text {
        switch survey.system {
        case .windows: Text("Keep Its Identity", bundle: .module)
        case .linux, .freeBSD, .android: Text("Keep Its MAC Address", bundle: .module)
        case .macOS: Text("Keep Its Identifier", bundle: .module)
        }
    }

    private var footer: Text {
        let kept = creator.identityChoice == .keep
        switch survey.system {
        case .windows:
            guard kept else {
                return Text("Windows sees a new PC and may ask to be activated again.", bundle: .module)
            }
            return survey.systemUUID == nil
                ? Text(
                    "\(survey.identityLine(in: .app)) Windows sees the same PC, which its activation follows.",
                    bundle: .module)
                : Text("Windows sees the same PC, which its activation follows.", bundle: .module)
        case .linux, .freeBSD, .android:
            return kept
                ? Text(verbatim: survey.identityLine(in: .app))
                : Text("It gets a new MAC address: a network set up for the old one stays down.", bundle: .module)
        case .macOS:
            return Text(verbatim: ImportSurvey.macIdentityText(kept: kept, in: .app))
        }
    }
}

struct OtherDisksSection: View {
    @Bindable var creator: MachineCreatorModel
    let survey: ImportSurvey

    var body: some View {
        Section {
            Toggle(isOn: $creator.bringsOtherDisks) {
                Text("Bring Its Other Disks", bundle: .module)
                Text(
                    verbatim: survey.otherDisks.map {
                        "\(ImportProblem.shown($0.file)): \($0.virtualSize.map { Formats.size($0) } ?? "ASIF")"
                    }.formatted(.list(type: .and))
                )
                .foregroundStyle(.primary)
            }
            .accessibilityIdentifier("creator.import.otherDisks")
        }
    }
}
