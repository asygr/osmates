import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Add Store…: where the store is and this Mac's own access key; then the recovery key an empty store is made with,
// shown before it's sent, or this Mac's request to join a store that has Macs (ADR-0260 points 5, 7 and 15).
struct AddStoreSheet: View {
    @Environment(RoamingSettingsModel.self) private var settings
    @Bindable var model: AddStoreModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(SettingsNavigation.self) private var navigation: SettingsNavigation?
    @Environment(\.openWindow) private var openWindow
    @Environment(SoftwareUpdater.self) private var updater: SoftwareUpdater?
    @FocusState private var isNameFocused: Bool
    @State private var keySheet: StoreKeySheet.Purpose?

    var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            switch model.step {
            case .store: storeForm
            case .needsRecoveryKey(let summary): recoveryKey(summary)
            case .created(let summary): created(summary)
            case .existing(let summary): existing(summary)
            case .requested(let summary, let request): requested(summary, request)
            }
            if let problem = model.problem {
                ExplanationView(RoamingRecovery.explanation(problem), perform: perform)
                    .accessibilityIdentifier("roaming.addStore.problem")
                if model.made != nil, case .needsRecoveryKey = model.step {
                    Warning(
                        Text("The store may have been made with this key. Keep it until you know.", bundle: .module))
                }
            }
        } leading: {
            if model.isSending {
                WaitingSpinner(label: String(localized: "Talking to the store", bundle: .module))
            }
        } buttons: {
            buttons
        }
        // Escape always has an action: with none, SwiftUI keeps the key from Cancel while a text field has the focus.
        .onExitCommand { dismiss() }
        .onAppear { isNameFocused = true }
        .onDisappear { model.close() }
        // Joined with the key, Add Store is done; Cancel comes back to its choices.
        .sheet(item: $keySheet, onDismiss: closeIfJoined) {
            StoreKeySheet(purpose: $0)
                .environment(settings)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("roaming.addStore")
    }

    @ViewBuilder private var storeForm: some View {
        PageTitle(
            title: String(localized: "Add a Store", bundle: .module),
            lead: String(localized: "An S3 bucket that keeps your roaming machines, encrypted.", bundle: .module),
            font: .title2)
        Form {
            field(String(localized: "Name", bundle: .module), text: $model.name, identifier: "name") {
                if !model.name.isEmpty, !model.isNameValid {
                    ProblemLabel(
                        String(localized: "Letters, digits, dots, dashes and underscores, up to 64.", bundle: .module),
                        severity: .error)
                } else if model.isNameTaken {
                    ProblemLabel(
                        String(localized: "This Mac has a store by this name.", bundle: .module), severity: .error)
                } else {
                    FormDetail(String(localized: "What this Mac calls it.", bundle: .module))
                }
            }
            .focused($isNameFocused)
            field(String(localized: "Endpoint", bundle: .module), text: $model.endpoint, identifier: "endpoint") {
                if let refusal = model.endpointRefusal {
                    ProblemLabel(refusal.description(in: .app), severity: .error)
                } else if let tier = model.tier {
                    FormDetail(RoamingWords.tier(tier, tested: false))
                }
            }
            field(
                String(
                    localized: "store.region", defaultValue: "Region", bundle: .module,
                    comment: "The region of a bucket, as us-east-1"),
                text: $model.region, identifier: "region"
            ) {}
            field(String(localized: "Bucket", bundle: .module), text: $model.bucket, identifier: "bucket") {}
            field(String(localized: "Prefix", bundle: .module), text: $model.prefix, identifier: "prefix") {
                if model.isPrefixValid {
                    FormDetail(
                        String(localized: "Several stores can share a bucket under other prefixes.", bundle: .module))
                } else {
                    ProblemLabel(
                        String(localized: "Letters, digits, -, _, . and / between names.", bundle: .module),
                        severity: .error)
                }
            }
            LabeledContent {
                ValueStack {
                    Toggle(isOn: $model.pathStyle) {
                        Text("Path-Style Addresses", bundle: .module)
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("roaming.addStore.pathStyle")
                    FormDetail(String(localized: "For providers that put the bucket in the path.", bundle: .module))
                }
            } label: {
                Text("Path-Style Addresses", bundle: .module)
            }
            field(
                String(localized: "Access Key ID", bundle: .module), text: $model.accessKeyID, identifier: "accessKeyID"
            ) {
                FormDetail(
                    String(localized: "This Mac’s own access key. Each Mac of the store has its own.", bundle: .module))
            }
            LabeledContent {
                ValueStack {
                    SecureField(text: $model.secret) {
                        Text("Secret Access Key", bundle: .module)
                    }
                    .labelsHidden()
                    .textContentType(.password)
                    .accessibilityIdentifier("roaming.addStore.secret")
                    FormDetail(String(localized: "OSMates keeps it in your Keychain.", bundle: .module))
                }
            } label: {
                Text("Secret Access Key", bundle: .module)
            }
        }
        .dialogForm()
    }

    private func field<Detail: View>(
        _ label: String, text: Binding<String>, identifier: String, @ViewBuilder detail: () -> Detail
    ) -> some View {
        let detail = detail()
        return LabeledContent {
            ValueStack {
                TextField(text: text, prompt: identifier == "prefix" ? Text("Optional", bundle: .module) : nil) {
                    Text(verbatim: label)
                }
                .labelsHidden()
                .autocorrectionDisabled()
                .accessibilityIdentifier("roaming.addStore.\(identifier)")
                detail
            }
        } label: {
            Text(verbatim: label)
        }
    }

    @ViewBuilder private func recoveryKey(_ summary: RoamingStoreSummary) -> some View {
        PageTitle(
            title: String(localized: "Create “\(summary.name)”", bundle: .module),
            lead: String(
                localized:
                    "A new store needs a recovery key. No Mac keeps it: it opens the store’s machines if every Mac is lost.",
                bundle: .module),
            font: .title2)
        ChoiceList(
            label: String(localized: "Recovery Key", bundle: .module),
            choices: [
                .init(
                    id: AddStoreModel.KeyChoice.new, title: String(localized: "New Recovery Key", bundle: .module),
                    detail: String(localized: "OSMates makes one and shows it once.", bundle: .module), symbol: "key",
                    identifier: "roaming.addStore.newKey"),
                .init(
                    id: AddStoreModel.KeyChoice.typed, title: String(localized: "A Key I Have", bundle: .module),
                    detail: String(localized: "Type one you kept, such as this Mac’s.", bundle: .module),
                    symbol: "keyboard", identifier: "roaming.addStore.typedKey"),
            ],
            selection: Binding(get: { model.keyChoice }, set: { if let choice = $0 { model.keyChoice = choice } }))
        switch model.keyChoice {
        case .new:
            if let made = model.made {
                ShownRecoveryKey(text: made, identifier: "roaming.addStore")
            }
        case .typed:
            TypedRecoveryKey(text: $model.typedKey, identifier: "roaming.addStore")
        }
    }

    @ViewBuilder private func created(_ summary: RoamingStoreSummary) -> some View {
        SymbolTitle(
            symbol: "checkmark.circle",
            title: String(localized: "“\(summary.name)” is ready.", bundle: .module),
            lead: String(localized: "Its machines can move to any Mac you add to it.", bundle: .module))
        if let fingerprint = summary.fingerprint {
            StoreFingerprint(fingerprint: fingerprint)
        }
    }

    @ViewBuilder private func existing(_ summary: RoamingStoreSummary) -> some View {
        PageTitle(
            title: String(localized: "Join “\(summary.name)”", bundle: .module),
            lead: String(
                localized:
                    "This store has Macs already. One of them approves this Mac, or you join with the store’s recovery key.",
                bundle: .module),
            font: .title2)
        if let fingerprint = summary.fingerprint {
            StoreFingerprint(fingerprint: fingerprint)
        }
        if model.madeUnused {
            Warning(Text("Another Mac made “\(summary.name)” meanwhile. Your new key isn’t used.", bundle: .module))
        }
    }

    @ViewBuilder private func requested(
        _ summary: RoamingStoreSummary, _ request: RoamingSettingsModel.JoinRequest
    ) -> some View {
        SymbolTitle(
            symbol: "hourglass",
            title: String(localized: "Waiting for Approval", bundle: .module),
            lead: String(
                localized:
                    "On a Mac of “\(summary.name)”, open Settings > Roaming and approve this Mac. Both show the same two keys.",
                bundle: .module))
        Form {
            KeyRow(
                label: String(localized: "This Mac’s key", bundle: .module), fingerprint: request.thisMac.fingerprint)
            KeyRow(label: String(localized: "The store’s key", bundle: .module), fingerprint: request.storeFingerprint)
        }
        .dialogForm()
    }

    @ViewBuilder private var buttons: some View {
        switch model.step {
        case .store:
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(String(localized: "Add Store", bundle: .module)) { Task { await model.add() } }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canAdd)
                .accessibilityIdentifier("roaming.addStore.add")
        case .needsRecoveryKey:
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(String(localized: "Back", bundle: .module)) { model.back() }
                .disabled(model.isSending)
            Button(String(localized: "Create Store", bundle: .module)) { Task { await model.create() } }
                .buttonStyle(.glassProminent)
                .disabled(!model.canCreate)
                .accessibilityIdentifier("roaming.addStore.create")
                .onAppear { model.makeKey() }
        case .existing(let summary):
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(String(localized: "Join with Recovery Key…", bundle: .module)) {
                keySheet = .join(store: summary.name)
            }
            .buttonStyle(.glass)
            Button(String(localized: "Ask to Join", bundle: .module)) { Task { await model.askToJoin() } }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(model.isSending)
                .accessibilityIdentifier("roaming.addStore.askToJoin")
        case .created, .requested:
            Button(String(localized: "Done", bundle: .module)) { dismiss() }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("roaming.addStore.done")
        }
    }

    private var isDone: Bool {
        switch model.step {
        case .created, .requested: true
        case .store, .needsRecoveryKey, .existing: false
        }
    }

    private func closeIfJoined() {
        guard case .existing(let summary) = model.step, settings.store(summary.name)?.summary.joined == true else {
            return
        }
        dismiss()
    }

    private func perform(_ action: RecoveryAction) {
        RoamingRecovery.perform(
            action, openURL: openURL, settings: navigation, openWindow: openWindow, updater: updater,
            dismiss: dismiss)
    }
}

// Approve…: both keys large, to compare with what the other Mac shows. Approve sends the fingerprint shown, so a
// request that changed meanwhile fails in osmatesd (ADR-0260 point 7).
struct ApproveMacSheet: View {
    @Environment(RoamingSettingsModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let approval: RoamingSettingsView.Approval

    var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            SymbolTitle(
                symbol: "checkmark.shield",
                title: approval.device.name.map { String(localized: "Approve “\($0)”?", bundle: .module) }
                    ?? String(localized: "Approve a Mac whose name doesn’t open?", bundle: .module),
                lead: String(localized: "Approve it only if that Mac shows the same two keys.", bundle: .module))
            Form {
                KeyRow(label: String(localized: "Its key", bundle: .module), fingerprint: approval.device.fingerprint)
                KeyRow(
                    label: String(localized: "The store’s key", bundle: .module), fingerprint: approval.storeFingerprint
                )
            }
            .dialogForm()
            FormDetail(
                String(
                    localized: "On that Mac, Settings > Roaming shows both under “\(approval.store)”.", bundle: .module)
            )
        } buttons: {
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(String(localized: "Approve", bundle: .module)) {
                dismiss()
                Task { await model.approve(approval.device, in: approval.store) }
            }
            .buttonStyle(.glassProminent)
            .accessibilityIdentifier("roaming.approve.approve")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("roaming.approve")
    }
}

// Join with Recovery Key… and a store's Replace Recovery Key…: a key typed to join, or one made here and shown before
// it's sent (ADR-0260 points 7 and 15).
struct StoreKeySheet: View {
    enum Purpose: Identifiable, Hashable {
        case join(store: String)
        case replace(store: String)

        var id: Self { self }

        var store: String {
            switch self {
            case .join(let store), .replace(let store): store
            }
        }
    }

    @Environment(RoamingSettingsModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(SettingsNavigation.self) private var navigation: SettingsNavigation?
    @Environment(\.openWindow) private var openWindow
    @Environment(SoftwareUpdater.self) private var updater: SoftwareUpdater?
    let purpose: Purpose
    @State private var typed = ""
    @State private var made: Data?
    @State private var problem: (any Error)?
    @State private var isSending = false
    @State private var isDone = false

    var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            switch purpose {
            case .join(let store):
                PageTitle(
                    title: String(localized: "Join “\(store)” with Its Recovery Key", bundle: .module),
                    lead: String(
                        localized: "The key the store was made with. This Mac joins without an approval.",
                        bundle: .module),
                    font: .title2)
                TypedRecoveryKey(text: $typed, identifier: "roaming.join")
            case .replace(let store):
                PageTitle(
                    title: String(localized: "Replace “\(store)”’s Recovery Key", bundle: .module),
                    lead: String(
                        localized:
                            "OSMates shows the key once and keeps no copy. Keep it off your Macs, where you keep passwords.",
                        bundle: .module),
                    font: .title2)
                if let made {
                    ShownRecoveryKey(text: RecoveryKey.text(of: made), identifier: "roaming.replaceKey")
                }
                Warning(
                    Text(
                        "Checkpoints from now on open with the new key alone. The old one opens older checkpoints until the store deletes them.",
                        bundle: .module))
                // Said here, with the key: Settings' own alert would wait behind the sheet until Done.
                if isDone, !model.notResealed.isEmpty {
                    Warning(
                        Text(
                            "The TPM key of \(model.notResealed.formatted(.list(type: .and))) keeps the recovery key it had: this Mac couldn’t open or write it.",
                            bundle: .module))
                }
            }
            if let problem {
                ExplanationView(RoamingRecovery.explanation(problem), perform: perform)
                    .accessibilityIdentifier("roaming.storeKey.problem")
            }
        } leading: {
            if isSending {
                WaitingSpinner(label: String(localized: "Talking to the store", bundle: .module))
            }
        } buttons: {
            if isDone {
                Button(String(localized: "Done", bundle: .module)) { dismiss() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                send
            }
        }
        // Escape always has an action: with none, SwiftUI keeps the key from Cancel while a text field has the focus.
        .onExitCommand { dismiss() }
        .onAppear {
            if case .replace = purpose, made == nil { made = RecoveryKey.makeSecret() }
        }
        .onDisappear {
            typed = ""
            made = nil
            if isDone { model.notResealed = [] }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("roaming.storeKey")
    }

    @ViewBuilder private var send: some View {
        switch purpose {
        case .join(let store):
            let key = RecoveryKey.secret(fromText: typed)
            Button(String(localized: "Join", bundle: .module)) {
                guard let key else { return }
                run(.join(store: store, recoveryKey: key), closes: true)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(key == nil ? nil : .defaultAction)
            .disabled(key == nil || isSending)
            .accessibilityIdentifier("roaming.join.join")
        case .replace(let store):
            Button(String(localized: "Replace Recovery Key", bundle: .module)) {
                guard let made else { return }
                run(.replaceRecoveryKey(store: store, recoveryKey: made), closes: false)
            }
            .buttonStyle(.glassProminent)
            .disabled(made == nil || isSending)
            .accessibilityIdentifier("roaming.replaceKey.replace")
        }
    }

    // A replaced key stays on screen until Done, and after a failure for Try Again with the same key.
    private func run(_ request: RoamingRequest, closes: Bool) {
        Task {
            isSending = true
            problem = await model.send(request)
            isSending = false
            if problem == nil {
                if closes { dismiss() } else { isDone = true }
            }
        }
    }

    private func perform(_ action: RecoveryAction) {
        RoamingRecovery.perform(
            action, openURL: openURL, settings: navigation, openWindow: openWindow, updater: updater,
            dismiss: dismiss)
    }
}

// Replace Access Key…: this Mac's new access key to the store, which must open the same store (ADR-0260 point 5).
struct AccessKeySheet: View {
    @Environment(RoamingSettingsModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(SettingsNavigation.self) private var navigation: SettingsNavigation?
    @Environment(\.openWindow) private var openWindow
    @Environment(SoftwareUpdater.self) private var updater: SoftwareUpdater?
    let store: String
    @State private var accessKeyID = ""
    @State private var secret = ""
    @State private var problem: (any Error)?
    @State private var isSending = false

    var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            PageTitle(
                title: String(localized: "Replace the Access Key of “\(store)”", bundle: .module),
                lead: String(
                    localized: "This Mac’s own key to the bucket. Delete the old one at your provider once this works.",
                    bundle: .module),
                font: .title2)
            Form {
                LabeledContent {
                    TextField(text: $accessKeyID) {
                        Text("Access Key ID", bundle: .module)
                    }
                    .labelsHidden()
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("roaming.accessKey.id")
                } label: {
                    Text("Access Key ID", bundle: .module)
                }
                LabeledContent {
                    SecureField(text: $secret) {
                        Text("Secret Access Key", bundle: .module)
                    }
                    .labelsHidden()
                    .textContentType(.password)
                    .accessibilityIdentifier("roaming.accessKey.secret")
                } label: {
                    Text("Secret Access Key", bundle: .module)
                }
            }
            .dialogForm()
            if let problem {
                ExplanationView(RoamingRecovery.explanation(problem), perform: perform)
                    .accessibilityIdentifier("roaming.accessKey.problem")
            }
        } leading: {
            if isSending {
                WaitingSpinner(label: String(localized: "Testing the key", bundle: .module))
            }
        } buttons: {
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(String(localized: "Replace", bundle: .module)) {
                Task {
                    isSending = true
                    problem = await model.send(
                        .replaceCredential(store: store, accessKeyID: accessKeyID, secret: secret))
                    isSending = false
                    if problem == nil { dismiss() }
                }
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(accessKeyID.isEmpty || secret.isEmpty || isSending)
            .accessibilityIdentifier("roaming.accessKey.replace")
        }
        .onDisappear { secret = "" }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("roaming.accessKey")
    }

    private func perform(_ action: RecoveryAction) {
        RoamingRecovery.perform(
            action, openURL: openURL, settings: navigation, openWindow: openWindow, updater: updater,
            dismiss: dismiss)
    }
}

// A fingerprint large enough to compare digit by digit, which VoiceOver spells.
struct KeyRow: View {
    let label: String
    let fingerprint: DeviceFingerprint

    var body: some View {
        LabeledContent {
            Text(verbatim: fingerprint.short)
                .font(.title3.monospaced())
                .textSelection(.enabled)
                .accessibilityValue(Text(verbatim: RoamingWords.spelled(fingerprint)))
        } label: {
            Text(verbatim: label)
        }
    }
}

struct StoreFingerprint: View {
    let fingerprint: DeviceFingerprint

    var body: some View {
        Form {
            KeyRow(label: String(localized: "Fingerprint", bundle: .module), fingerprint: fingerprint)
        }
        .dialogForm()
        FormDetail(String(localized: "Each Mac of the store shows the same.", bundle: .module))
    }
}

// A recovery key made here, shown this once.
struct ShownRecoveryKey: View {
    let text: String
    let identifier: String

    var body: some View {
        Text(verbatim: text)
            .monospaced()
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("\(identifier).key")
        ButtonRow {
            Button(String(localized: "Copy Recovery Key", bundle: .module)) { copyToPasteboard(text) }
                .accessibilityIdentifier("\(identifier).copy")
        }
        .controlSize(.large)
        Warning(
            Text("Write it down or keep it in a password manager now: OSMates can’t show it again.", bundle: .module))
    }
}

// A recovery key typed, checked by its checksum as it's typed. It takes the focus as it shows: the step or the sheet
// that shows it asks for nothing else.
struct TypedRecoveryKey: View {
    @Binding var text: String
    let identifier: String
    @FocusState private var isFocused: Bool

    var body: some View {
        ValueStack {
            TextField(text: $text, prompt: Text(verbatim: "XXXX-XXXX-…")) {
                Text("Recovery Key", bundle: .module)
            }
            .monospaced()
            .autocorrectionDisabled()
            .focused($isFocused)
            .onAppear { isFocused = true }
            .accessibilityIdentifier("\(identifier).recoveryKey")
            if !text.isEmpty, RecoveryKey.secret(fromText: text) == nil {
                ProblemLabel(String(localized: "That isn’t a recovery key.", bundle: .module), severity: .error)
            }
        }
    }
}
