import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// The name, the tools and how long it lasts; once made, its secret this once with Copy (ADR-0150 point 8).
public struct NewTokenSheet: View {
    @Environment(RemoteSettingsModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var profile = AgentProfile.operator
    @State private var expires = false
    @State private var days = 30
    @State private var isMaking = false

    public init(name: String = "") {
        _name = State(initialValue: name)
    }

    public var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            if let created = model.created {
                made(created)
            } else {
                form
            }
        } leading: {
            if isMaking {
                WaitingSpinner(label: String(localized: "Making the token", bundle: .module))
            }
        } buttons: {
            buttons
        }
        // Done is the default once the token shows; Cancel answers Escape before.
        .onExitCommand(perform: model.created == nil ? nil : { dismiss() })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.remote.tokenSheet")
    }

    @ViewBuilder private var form: some View {
        PageTitle(
            title: String(localized: "New Token", bundle: .module),
            lead: String(localized: "For one client, which shows it to connect.", bundle: .module), font: .title2)
        Form {
            TextField(text: $name, prompt: Text("The client it is for", bundle: .module)) {
                Text("Name", bundle: .module)
            }
            .accessibilityIdentifier("settings.remote.tokenName")
            LabeledContent {
                ValueStack {
                    Picker(selection: $profile) {
                        ForEach(AgentProfile.ordered, id: \.self) { profile in
                            Text(verbatim: profile.title).tag(profile)
                        }
                    } label: {
                        Text("Tools", bundle: .module)
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier("settings.remote.tokenProfile")
                    FormDetail(profile.detail)
                }
            } label: {
                Text("Tools", bundle: .module)
            }
            Toggle(isOn: $expires) {
                Text("Expires", bundle: .module)
            }
            if expires {
                LabeledContent {
                    Stepper(value: $days, in: RemoteToken.days) {
                        Text("^[\(days) day](inflect: true)", bundle: .module)
                    }
                } label: {
                    Text("After", bundle: .module)
                }
            }
        }
        .dialogForm()
    }

    @ViewBuilder private func made(_ created: RemoteTokenCreated) -> some View {
        PageTitle(
            title: String(localized: "Token “\(created.token.name)”", bundle: .module),
            lead: String(
                localized: "Copy it now: OSMates keeps only a hash of it and can’t show it again.", bundle: .module),
            font: .title2)
        Text(verbatim: created.secret)
            .monospaced()
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("settings.remote.secret")
        ButtonRow {
            Button {
                copyToPasteboard(created.secret)
            } label: {
                Text("Copy Token", bundle: .module)
            }
            .accessibilityIdentifier("settings.remote.copyToken")
            Button {
                copyToPasteboard(RemoteSettingsModel.header(for: created.secret))
            } label: {
                Text("Copy Header", bundle: .module)
            }
            .accessibilityIdentifier("settings.remote.copyHeader")
        }
        .controlSize(.large)
    }

    @ViewBuilder private var buttons: some View {
        if model.created == nil {
            Button(role: .cancel) {
                dismiss()
            } label: {
                Text("Cancel", bundle: .module)
            }
            .keyboardShortcut(.cancelAction)
            Button {
                isMaking = true
                Task {
                    await model.createToken(named: name, profile: profile, days: expires ? days : nil)
                    isMaking = false
                }
            } label: {
                Text("Make Token", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || isMaking)
            .accessibilityIdentifier("settings.remote.makeToken")
        } else {
            Button {
                dismiss()
            } label: {
                Text("Done", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("settings.remote.done")
        }
    }
}
