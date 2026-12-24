import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

struct AddMacView: View {
    @Bindable var model: AddMacModel
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack(path: $model.entries) {
            root
                .toolbar { cancel }
                .navigationDestination(for: AddMacModel.Entry.self) { entry in
                    entryView(entry).toolbar { if model.step != .start { cancel } }
                }
        }
        // A swipe would leave the Mac asking about a phone that is gone.
        .interactiveDismissDisabled(isBusy)
        .onDisappear { model.cancel() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { model.cameBack() } }
        .onChange(of: model.step) { announce() }
    }

    private var isBusy: Bool {
        switch model.step {
        case .asking, .comparing: true
        case .start, .failed, .added: false
        }
    }

    private var isAdded: Bool { if case .added = model.step { true } else { false } }

    @ToolbarContentBuilder private var cancel: some ToolbarContent {
        if !isAdded {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", systemImage: "xmark", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private var root: some View {
        AddMacStartView(model: model)
            .navigationTitle("Add a Mac")
            .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func entryView(_ entry: AddMacModel.Entry) -> some View {
        Group {
            switch model.step {
            case .start:
                switch entry {
                case .code: ScanCodeView(model: model)
                case .address: AddressView(model: model)
                }
            case .asking(let macName): AskingView(macName: macName)
            case .comparing(let comparison): ComparisonView(comparison: comparison, model: model)
            case .failed(let failure, let macName): PairingFailedView(failure: failure, macName: macName, model: model)
            case .added(let mac): AddedView(mac: mac) { done() }
            }
        }
        .navigationBarBackButtonHidden(model.step != .start)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func done() {
        app.leaveDemo()
        dismiss()
    }

    private func announce() {
        switch model.step {
        case .failed(let failure, let macName):
            AccessibilityNotification.Announcement(failure.title(mac: macName)).post()
        case .added(let mac):
            AccessibilityNotification.Announcement(String(localized: "“\(mac.name)” Is Added")).post()
        case .start, .asking, .comparing: break
        }
    }
}

private struct AddMacStartView: View {
    let model: AddMacModel

    var body: some View {
        ContentUnavailableView {
            Label("Scan the Code on Your Mac", systemImage: "qrcode.viewfinder")
        } description: {
            Text("On your Mac, open OSMates > Settings > Remote, then click Add iPhone or iPad.")
        } actions: {
            Group {
                Button("Scan Code") { model.entries = [.code] }
                    .buttonStyle(.borderedProminent)
                Button("Enter Address Instead") { model.entries = [.address] }
            }
            .pageActions()
        }
    }
}

private struct AddressView: View {
    @Bindable var model: AddMacModel
    @FocusState private var isFocused: Bool

    var body: some View {
        Form {
            Section {
                LabeledContent("Address") {
                    TextField("Address", text: $model.address, prompt: Text(verbatim: "mac-studio.local"))
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit { model.connect() }
                        .besideLabel()
                        .focused($isFocused)
                }
            } footer: {
                Text(
                    "On your Mac, open OSMates > Settings > Remote, click Add iPhone or iPad, then choose to compare a number. The address is shown there."
                )
            }
        }
        .navigationTitle("Address")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Connect") { model.connect() }.disabled(!model.canConnect)
            }
        }
        .onAppear { isFocused = true }
    }
}

private struct AskingView: View {
    let macName: String?

    var body: some View {
        ContentUnavailableView {
            ProgressView().controlSize(.large)
        } description: {
            if let macName { Text("Connecting to “\(macName)”…") } else { Text("Connecting…") }
        }
        .navigationTitle("Add a Mac")
    }
}

private struct ComparisonView: View {
    let comparison: AddMacModel.Comparison
    let model: AddMacModel
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        ScrollView {
            VStack {
                Text("Does Your Mac Show the Same Number?")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: digits)
                    .font(.largeTitle.monospacedDigit().bold())
                    .dynamicTypeSize(.xxxLarge...)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .padding()
                    .accessibilityLabel(Text(verbatim: comparison.digits))
                    .speechSpellsOutCharacters()
                if comparison.asksHere {
                    Text("Compare all six digits.")
                        .foregroundStyle(.secondary)
                    // Pinned to the bottom they would cover the digits at these sizes.
                    if textSize.isAccessibilitySize { AnswerButtons(model: model) }
                } else {
                    Text("If it does, click Allow on your Mac.")
                        .multilineTextAlignment(.center)
                    ProgressView().padding()
                }
            }
            .padding()
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            if comparison.asksHere, !textSize.isAccessibilitySize { AnswerButtons(model: model) }
        }
        .navigationTitle(comparison.macName.map { Text(verbatim: $0) } ?? Text("Add a Mac"))
    }

    // Two groups are easier to compare than one.
    private var digits: String { "\(comparison.digits.prefix(3)) \(comparison.digits.dropFirst(3))" }
}

private struct AnswerButtons: View {
    let model: AddMacModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { answers(width: nil).lineLimit(1) }
            VStack { answers(width: .infinity) }
        }
        // Neither answer looks like the expected one.
        .buttonStyle(.glass)
        .controlSize(.large)
        .frame(maxWidth: 480)
        .padding()
    }

    @ViewBuilder private func answers(width: CGFloat?) -> some View {
        Button {
            model.otherDigits()
        } label: {
            Text("Different Number").frame(maxWidth: width)
        }
        Button {
            model.sameDigits()
        } label: {
            Text("Same Number").frame(maxWidth: width)
        }
    }
}

private struct AddedView: View {
    let mac: PairedMac
    let done: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("“\(mac.name)” Is Added", systemImage: "checkmark.circle")
        } description: {
            Text("You can see its machines on this \(Device.name) now.")
        } actions: {
            Group {
                Button("Done", action: done).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .pageActions()
        }
        .navigationTitle("Add a Mac")
    }
}
