import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// What a machine can be made from, each system once; a row chosen shows its form at once (ADR-0258). A file dropped
// here opens its system's form (ADR-0122).
struct CreatorSystemList: View {
    let creator: MachineCreatorModel
    let host: CreatorHost
    let offersAssistant: Bool
    @Binding var selection: String?
    // The arrows choose a system as soon as the sheet shows.
    @FocusState private var isFocused: Bool

    static let assistantID = "assistant"

    var body: some View {
        List(selection: $selection) {
            if offersAssistant {
                Text("Describe It", bundle: .module)
                    .tag(Self.assistantID)
                    .accessibilityIdentifier("creator.assistant.row")
            }
            if !creator.templateMachines.isEmpty {
                Section {
                    ForEach(creator.templateMachines) { template in
                        Text(verbatim: template.name)
                            .tag(MachineCreatorModel.id(of: template))
                            .accessibilityValue(Text(verbatim: CreatorWords.detail(of: template)))
                            .accessibilityIdentifier("creator.template.\(template.name)")
                    }
                } header: {
                    Text("Templates", bundle: .module)
                }
            }
            if creator.hasOrganizationSection {
                organizationSection
            }
            ForEach(CreatorSystem.Group.allCases, id: \.self) { group in
                let systems = creator.systems.filter { $0.group == group }
                if !systems.isEmpty {
                    Section {
                        ForEach(systems) { system in
                            Text(verbatim: CreatorWords.title(of: system))
                                .tag(system.id)
                                .accessibilityIdentifier("creator.system.\(system.id)")
                        }
                    } header: {
                        Text(verbatim: CreatorWords.title(of: group))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .focused($isFocused)
        .onAppear { isFocused = true }
        .accessibilityLabel(Text("Choose a System", bundle: .module))
        .accessibilityIdentifier("creator.systems")
        .disabled(creator.isCreating || creator.isCheckingOpenedFile)
        .dropDestination(for: URL.self, isEnabled: !creator.isCreating) { urls, _ in
            host.tookDrop(urls, "creator.systems")
            guard let url = urls.first(where: \.isFileURL) else { return }
            let opened = host.opened(url, [.iso, .ipsw, .machine])
            creator.back()
            Task { await creator.open(opened) }
        }
        .dropConfiguration { _ in .oneFile }
        .accessibilityDropPoint(.center, description: Text("Create a machine from this file", bundle: .module))
    }

    // The organization's images; one whose signature doesn't hold can't be chosen (ADR-0197).
    private var organizationSection: some View {
        Section {
            ForEach(creator.organizationImages) { image in
                Text(verbatim: CreatorWords.title(of: image))
                    .tag(MachineCreatorModel.id(of: image))
                    .selectionDisabled(!image.isPullable)
                    .help(CreatorWords.lead(of: image))
                    .accessibilityValue(Text(verbatim: CreatorWords.lead(of: image)))
                    .accessibilityIdentifier("creator.image.\(image.id)")
            }
            ForEach(creator.organizationImageProblems, id: \.repository) { problem in
                ProblemLabel(CreatorWords.problem(problem), severity: .warning)
                    .accessibilityIdentifier("creator.organizationProblem")
            }
            if let failure = creator.organizationImagesFailure {
                ExplanationView(Explanation(failure))
                    .accessibilityIdentifier("creator.organizationFailure")
            }
        } header: {
            Text("Organization Images", bundle: .module)
        }
    }
}
