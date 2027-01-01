import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// The proxy a VPN Compatible machine goes out through, or none; the password goes to the Keychain and never comes back
// to the field (ADR-0301).
struct ProxySheet: View {
    let model: MachineSettingsModel
    @State var draft: ProxyDraft
    @State private var refusal: (any Error)?
    @State private var isChanging = false
    @Environment(\.dismiss) private var dismiss

    init(model: MachineSettingsModel) {
        self.model = model
        _draft = State(initialValue: ProxyDraft(model.proxy))
    }

    var body: some View {
        let check = model.checkProxy(draft)
        Form {
            Section {
                Picker(selection: $draft.kind) {
                    Text("None", bundle: .module).tag(NetworkProxy.Kind?.none)
                    ForEach(NetworkProxy.Kind.allCases, id: \.self) { kind in
                        Text(verbatim: kind.title).tag(NetworkProxy.Kind?.some(kind))
                    }
                } label: {
                    Text("Type", bundle: .module)
                }
                .accessibilityIdentifier("settings.proxy.kind")
                if draft.kind != nil {
                    fields(check)
                }
                if let problem = problem(check) {
                    Label {
                        Text(verbatim: problem)
                    } icon: {
                        Image(systemName: "xmark.octagon.fill")
                            .symbolRenderingMode(.multicolor)
                            .accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("settings.proxy.problem")
                }
            } header: {
                Text("Proxy", bundle: .module)
            } footer: {
                Text(verbatim: MachineSettingsWords.proxyReach)
                    .foregroundStyle(.primary)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 380, idealWidth: 440)
        .presentationSizing(.fitted)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    dismiss()
                } label: {
                    Text("Cancel", bundle: .module)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    set(check)
                } label: {
                    Text("Change", bundle: .module)
                }
                .disabled(!check.isComplete || isChanging)
                .accessibilityIdentifier("settings.proxy.set")
            }
        }
        .onChange(of: draft) { refusal = nil }
    }

    @ViewBuilder private func fields(_ check: ProxyCheck) -> some View {
        TextField(text: $draft.host, prompt: Text(verbatim: "proxy.example.com")) {
            Text("Server", bundle: .module)
        }
        .autocorrectionDisabled()
        .onSubmit { set(check) }
        .accessibilityIdentifier("settings.proxy.host")
        TextField(text: $draft.port, prompt: Text(verbatim: draft.kind == .http ? "3128" : "1080")) {
            Text("Port", bundle: .module)
        }
        .onSubmit { set(check) }
        .accessibilityIdentifier("settings.proxy.port")
        TextField(text: $draft.username, prompt: Text("Optional", bundle: .module)) {
            Text("Username", bundle: .module)
        }
        .autocorrectionDisabled()
        .onSubmit { set(check) }
        .accessibilityIdentifier("settings.proxy.username")
        if !draft.username.isEmpty {
            SecureField(
                text: $draft.password,
                prompt: model.keepsProxyPassword(draft)
                    ? Text("In your Keychain", bundle: .module) : Text("Required", bundle: .module)
            ) {
                Text("Password", bundle: .module)
            }
            .onSubmit { set(check) }
            .accessibilityIdentifier("settings.proxy.password")
        }
    }

    private func problem(_ check: ProxyCheck) -> String? {
        if let refusal { return Explanation(refusal).shown.description }
        guard case .refused(let error) = check else { return nil }
        return error.description(in: .app)
    }

    private func set(_ check: ProxyCheck) {
        guard case .proxy(let proxy, let password) = check, !isChanging else { return }
        isChanging = true
        Task {
            let took = await model.setProxy(proxy, password: password)
            isChanging = false
            if took {
                dismiss()
            } else {
                refusal = model.error(of: .proxy)
            }
        }
    }
}
