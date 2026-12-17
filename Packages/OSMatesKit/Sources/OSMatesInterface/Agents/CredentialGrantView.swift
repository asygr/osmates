import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// No button takes Return, so Return never grants; osmatesd checks the machine's network access (ADR-0160 point 4).
public struct CredentialGrantView: View {
    private let model: CredentialsModel
    private let machines: [(id: VirtualMachineID, name: String)]
    private let perform: @MainActor (RecoveryAction) -> Void
    private let done: @MainActor () -> Void
    @State private var editor: CredentialGrantEditor
    @State private var isSaving = false

    public init(
        model: CredentialsModel, editor: CredentialGrantEditor, machines: [(id: VirtualMachineID, name: String)],
        perform: @escaping @MainActor (RecoveryAction) -> Void, done: @escaping @MainActor () -> Void
    ) {
        self.model = model
        self.machines = machines
        self.perform = perform
        self.done = done
        _editor = State(initialValue: editor)
    }

    public var body: some View {
        SheetPage {
            PageTitle(title: title, lead: lead, font: .title2)
            Form {
                if !editor.fixesCredential {
                    credentialPicker
                }
                if !editor.fixesMachine {
                    machinePicker
                }
                Picker(selection: $editor.length) {
                    ForEach(CredentialGrantEditor.Length.allCases, id: \.self) { length in
                        Text(verbatim: CredentialWords.length(length)).tag(length)
                    }
                } label: {
                    Text("Lasts", bundle: .module)
                }
                .accessibilityIdentifier("credentialGrant.length")
                if model.renews(editor) {
                    FormDetail(String(localized: "It keeps the placeholder the machine has.", bundle: .module))
                }
                Toggle(isOn: $editor.includesClones) {
                    Text("Clones keep it", bundle: .module)
                }
                .accessibilityIdentifier("credentialGrant.clones")
                if editor.includesClones {
                    FormDetail(
                        String(
                            localized: "A machine made with the agent sandbox preset never keeps it.", bundle: .module))
                }
            }
            .formStyle(.columns)
            .controlSize(.large)
        } notice: {
            if let problem = editor.problem {
                ExplanationView(CredentialWords.performable(problem)) { perform($0) }
                    .accessibilityIdentifier("credentialGrant.problem")
            }
        } buttons: {
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { done() }
                .keyboardShortcut(.cancelAction)
            Button(String(localized: "Grant", bundle: .module)) { save() }
                .buttonStyle(.glassProminent)
                .disabled(!editor.canSave || isSaving)
                .accessibilityIdentifier("credentialGrant.save")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("credentialGrant.sheet")
    }

    private var credential: CredentialSummary? {
        editor.credential.flatMap(model.credential)
    }

    private var machineName: String? {
        editor.machine.map { id in machines.first { $0.id == id }?.name ?? id.description }
    }

    private var title: String {
        if model.renews(editor), let credential, let machineName {
            return String(localized: "Grant “\(credential.name)” to “\(machineName)” Again", bundle: .module)
        }
        if editor.fixesMachine, !editor.fixesCredential, let machineName {
            return String(localized: "Grant a Credential to “\(machineName)”", bundle: .module)
        }
        return credential.map { String(localized: "Grant “\($0.name)”", bundle: .module) }
            ?? String(localized: "Grant a Credential", bundle: .module)
    }

    private var lead: String {
        let machine = machineName.map { "“\($0)”" } ?? String(localized: "The machine", bundle: .module)
        guard let variable = credential?.variable else {
            return String(
                localized:
                    "\(machine) holds only a placeholder. Its network access must allow each of the credential’s hosts.",
                bundle: .module)
        }
        return String(
            localized:
                "\(machine) holds only a placeholder, in \(variable). Its network access must allow each of the credential’s hosts.",
            bundle: .module)
    }

    private var credentialPicker: some View {
        Picker(selection: $editor.credential) {
            Text("Choose…", bundle: .module).tag(CredentialID?.none)
            ForEach(model.credentials, id: \.id) { credential in
                Text(verbatim: credential.name).tag(CredentialID?.some(credential.id))
            }
        } label: {
            Text("Credential", bundle: .module)
        }
        .accessibilityIdentifier("credentialGrant.credential")
    }

    private var machinePicker: some View {
        Picker(selection: $editor.machine) {
            Text("Choose…", bundle: .module).tag(VirtualMachineID?.none)
            ForEach(machines, id: \.id) { machine in
                Text(verbatim: machine.name).tag(VirtualMachineID?.some(machine.id))
            }
        } label: {
            Text("Machine", bundle: .module)
        }
        .accessibilityIdentifier("credentialGrant.machine")
    }

    private func save() {
        isSaving = true
        Task {
            var saving = editor
            let saved = await model.grant(&saving)
            editor = saving
            isSaving = false
            if saved {
                done()
            }
        }
    }
}
