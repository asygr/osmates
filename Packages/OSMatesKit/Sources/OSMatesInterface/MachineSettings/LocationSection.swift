import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Where an Android machine says it is, which applies at once (ADR-0296).
struct LocationSection: View {
    let model: MachineSettingsModel
    @State private var draft: PlaceDraft?

    // Choose a Place… opens its sheet and keeps the setting.
    private enum Choice: Hashable {
        case setting(MachineLocation?)
        case choosePlace
    }

    var body: some View {
        Section {
            Picker(selection: choice) {
                Text("Off", bundle: .module).tag(Choice.setting(nil))
                if let location = model.location {
                    Text(verbatim: MachineSettingsWords.location(location)).tag(Choice.setting(location))
                }
                Divider()
                Text("Choose a Place…", bundle: .module).tag(Choice.choosePlace)
            } label: {
                Text(MachineSettingsItem.location.title)
            }
            .disabled(model.applying.contains(.location))
            .accessibilityIdentifier("settings.location")
            .settingsItem(.location)
            SettingProblem(model.error(of: .location))
        } footer: {
            Text(
                "Android apps with permission get this place, never this Mac’s location. While it is off, they get the last place or, after a start, one in California that Android makes up. Clones start with it off.",
                bundle: .module
            )
            .accessibilityIdentifier("settings.locationFooter")
        }
        .sheet(isPresented: Binding(get: { draft != nil }, set: { if !$0 { draft = nil } })) {
            if let draft {
                PlaceSheet(model: model, draft: draft)
            }
        }
    }

    private var choice: Binding<Choice> {
        Binding(
            get: { .setting(model.location) },
            set: { choice in
                switch choice {
                case .setting(let location): Task { await model.setLocation(location) }
                case .choosePlace: draft = PlaceDraft(model.location)
                }
            })
    }
}

public struct PlaceSheet: View {
    private let model: MachineSettingsModel
    @State private var draft: PlaceDraft
    @Environment(\.dismiss) private var dismiss

    public init(model: MachineSettingsModel, draft: PlaceDraft) {
        self.model = model
        _draft = State(initialValue: draft)
    }

    public var body: some View {
        Form {
            Section {
                TextField(text: $draft.latitude) {
                    Text("Latitude", bundle: .module)
                }
                .accessibilityIdentifier("settings.place.latitude")
                .onSubmit(set)
                TextField(text: $draft.longitude) {
                    Text("Longitude", bundle: .module)
                }
                .accessibilityIdentifier("settings.place.longitude")
                .onSubmit(set)
                if draft.location == nil, !draft.latitude.isEmpty, !draft.longitude.isEmpty {
                    Label {
                        Text(verbatim: LocationError.invalidPlace.description(in: .app))
                    } icon: {
                        Image(systemName: "xmark.octagon.fill")
                            .symbolRenderingMode(.multicolor)
                            .accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("settings.place.problem")
                }
            } header: {
                Text("Place", bundle: .module)
            } footer: {
                Text("In degrees, such as 21.0285 and 105.8542.", bundle: .module)
                    .foregroundStyle(.primary)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 320, idealWidth: 400)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    dismiss()
                } label: {
                    Text("Cancel", bundle: .module)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(action: set) {
                    Text("Set", bundle: .module)
                }
                .disabled(draft.location == nil)
                .accessibilityIdentifier("settings.place.set")
            }
        }
        .accessibilityIdentifier("settings.place")
    }

    private func set() {
        guard let location = draft.location else { return }
        dismiss()
        Task { await model.setLocation(location) }
    }
}
