import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Describe It: the person's words, and Draft, which fills a system's form for them to check. The list has it only while
// Apple's on-device model is available (ADR-0201).
struct SetupAssistantPage: View {
    @Bindable var assistant: SetupAssistantModel
    let creator: MachineCreatorModel
    let cancel: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            PageTitle(
                title: String(localized: "Describe the Machine", bundle: .module),
                lead: String(
                    localized: "Apple Intelligence drafts it on this Mac. You check it before anything is created.",
                    bundle: .module))
            TextField(
                text: $assistant.words,
                prompt: Text("A Windows machine to test my installer", bundle: .module), axis: .vertical
            ) {
                Text("Description", bundle: .module)
            }
            .labelsHidden()
            .lineLimit(3...8)
            .textFieldStyle(.roundedBorder)
            .controlSize(.extraLarge)
            .focused($isFocused)
            .onAppear { isFocused = true }
            .disabled(assistant.isDrafting)
            .onSubmit(draft)
            .accessibilityIdentifier("creator.assistant.words")
            if assistant.isDrafting {
                ProgressView {
                    Text("Drafting…", bundle: .module)
                }
                .controlSize(.small)
            }
            if assistant.isTooLong {
                ProblemLabel(
                    String(localized: "Use at most \(MachineDraft.maximumWordsLength) characters.", bundle: .module),
                    severity: .error)
            }
            if let failure = assistant.failure {
                ProblemLabel(SetupAssistantWords.failure(failure), severity: .error)
                    .accessibilityIdentifier("creator.assistant.failure")
            }
            Spacer(minLength: 0)
        }
        .scenePadding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .safeAreaBar(edge: .bottom) {
            ActionBar {
                Button(role: .cancel, action: cancel) {
                    Text("Cancel", bundle: .module)
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("creator.cancel")
                if assistant.isDrafting {
                    Button {
                        assistant.stop()
                    } label: {
                        Text("Stop", bundle: .module)
                    }
                    .accessibilityIdentifier("creator.assistant.stop")
                } else {
                    Button(action: draft) {
                        Text("Draft", bundle: .module)
                    }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!assistant.canDraft)
                    .accessibilityIdentifier("creator.assistant.draft")
                }
            }
        }
        // A draft that ends later would replace the form chosen meanwhile.
        .onDisappear { assistant.stop() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("creator.assistant")
    }

    private func draft() {
        assistant.start(into: creator)
    }
}
