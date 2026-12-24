import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// The value goes from a secure field to osmatesd and is never shown or read back (ADR-0160 point 2).
public struct CredentialEditorView: View {
    private let model: CredentialsModel
    private let perform: @MainActor (RecoveryAction) -> Void
    private let done: @MainActor () -> Void
    @State private var editor: CredentialEditor
    @State private var value = ""
    @State private var isSaving = false

    public init(
        model: CredentialsModel, editor: CredentialEditor, perform: @escaping @MainActor (RecoveryAction) -> Void,
        done: @escaping @MainActor () -> Void
    ) {
        self.model = model
        self.perform = perform
        self.done = done
        _editor = State(initialValue: editor)
    }

    public var body: some View {
        SheetPage {
            PageTitle(
                title: CredentialWords.editorTitle(editor),
                lead: String(
                    localized: "Its value stays in your Keychain. A machine you grant it to holds only a placeholder.",
                    bundle: .module),
                font: .title2)
            Form {
                if editor.isNew {
                    TextField(text: $editor.name, prompt: Text(verbatim: "github")) {
                        Text("Name", bundle: .module)
                    }
                    .accessibilityIdentifier("credential.name")
                    FormDetail(
                        String(localized: "Lowercase letters, digits, hyphens and underscores.", bundle: .module))
                    FieldProblem(editor.problem(of: .name))
                }
                TextField(text: $editor.variable, prompt: Text(verbatim: "GH_TOKEN")) {
                    Text("Variable", bundle: .module)
                }
                .accessibilityIdentifier("credential.variable")
                FormDetail(
                    String(
                        localized: "Programs OSMates starts in a machine find the placeholder in this variable.",
                        bundle: .module))
                FieldProblem(editor.problem(of: .variable))
                valueFields
            }
            .formStyle(.columns)
            .controlSize(.large)
            PageSection(String(localized: "Hosts", bundle: .module)) {
                Text(
                    "The value goes only to these, over HTTPS. Each is an exact name; add :port for a port other than 443.",
                    bundle: .module
                )
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                ForEach($editor.uses) { $use in
                    UseFields(use: $use, problem: editor.problem(of: .use(use.id)), removable: editor.uses.count > 1) {
                        editor.removeUse(use.id)
                    }
                }
                Button(String(localized: "Add Host", bundle: .module)) { editor.addUse() }
                    .controlSize(.large)
                    .disabled(!editor.canAddUse)
                    .accessibilityIdentifier("credential.addHost")
            }
        } notice: {
            if let problem = editor.problem {
                ExplanationView(CredentialWords.performable(problem)) { perform($0) }
                    .accessibilityIdentifier("credential.problem")
            }
        } buttons: {
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { close() }
                .keyboardShortcut(.cancelAction)
            Button(saveTitle) { save() }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!editor.canSave(value: value) || isSaving)
                .accessibilityIdentifier("credential.save")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("credential.sheet")
        // Nothing of the value outlives the sheet.
        .onDisappear { value = "" }
    }

    @ViewBuilder private var valueFields: some View {
        if !editor.isNew, !editor.changesUses {
            Toggle(isOn: $editor.replacesValue) {
                Text("Replace the value", bundle: .module)
            }
            .accessibilityIdentifier("credential.replaceValue")
        }
        if editor.takesValue {
            SecureField(text: $value, prompt: Text("Required", bundle: .module)) {
                Text("Value", bundle: .module)
            }
            .accessibilityIdentifier("credential.value")
            if !editor.isNew, editor.changesUses {
                FormDetail(String(localized: "Changing where it goes takes its value again.", bundle: .module))
            }
            FieldProblem(editor.problem(of: .value, value: value))
        }
    }

    private var saveTitle: String {
        editor.isNew ? String(localized: "Add", bundle: .module) : String(localized: "Save", bundle: .module)
    }

    private func close() {
        value = ""
        done()
    }

    private func save() {
        isSaving = true
        Task {
            var saving = editor
            let saved =
                editor.isNew ? await model.add(&saving, value: value) : await model.change(&saving, value: value)
            editor = saving
            isSaving = false
            if saved {
                close()
            }
        }
    }
}

private struct UseFields: View {
    @Binding var use: CredentialEditor.Use
    let problem: CredentialError?
    let removable: Bool
    let remove: () -> Void

    var body: some View {
        Form {
            TextField(text: $use.host, prompt: Text(verbatim: "api.github.com")) {
                Text("Host", bundle: .module)
            }
            .accessibilityIdentifier("credential.host")
            Picker(selection: $use.place) {
                ForEach(CredentialEditor.Place.allCases, id: \.self) { place in
                    Text(verbatim: CredentialWords.kind(place)).tag(place)
                }
            } label: {
                Text("Sent As", bundle: .module)
            }
            .accessibilityIdentifier("credential.place")
            switch use.place {
            case .header:
                TextField(text: $use.field, prompt: Text(verbatim: "Authorization")) {
                    Text("Header Field", bundle: .module)
                }
                .accessibilityIdentifier("credential.field")
                TextField(text: $use.prefix, prompt: Text("None", bundle: .module)) {
                    Text("Before the Value", bundle: .module)
                }
                .accessibilityIdentifier("credential.prefix")
            case .query:
                TextField(text: $use.parameter, prompt: Text(verbatim: "key")) {
                    Text("Parameter", bundle: .module)
                }
                .accessibilityIdentifier("credential.parameter")
            case .basic:
                FormDetail(
                    String(
                        localized:
                            "The program in the machine names the user, and sends the placeholder as its password.",
                        bundle: .module))
            }
            FieldProblem(problem)
            if removable {
                Button(String(localized: "Remove Host", bundle: .module), action: remove)
                    .accessibilityIdentifier("credential.removeHost")
            }
        }
        .formStyle(.columns)
        .controlSize(.large)
    }
}

// In the words osmatesd would refuse the field with.
struct FieldProblem: View {
    private let problem: CredentialError?

    init(_ problem: CredentialError?) {
        self.problem = problem
    }

    var body: some View {
        if let problem {
            Label {
                Text(verbatim: problem.description(in: .app))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "xmark.octagon.fill")
                    .symbolRenderingMode(.multicolor)
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("credential.fieldProblem")
        }
    }
}
