import AppKit
import OSMatesDomain
import OSMatesPresentation
import SwiftUI
import UniformTypeIdentifiers

// Help > Collect Diagnostics…: each part, with what it holds one click away, before anything is read; each step over the
// same form, then the saved file, or the form with what failed (ADR-0100 point 14).
public struct DiagnosticsView: View {
    @Bindable var model: DiagnosticsModel
    @Environment(\.dismiss) private var dismiss

    public init(model: DiagnosticsModel) {
        self.model = model
    }

    public var body: some View {
        SheetPage {
            if case .saved(let url, let bytes, let leftOut) = model.phase {
                saved(url, bytes: bytes, leftOut: leftOut)
            } else {
                choosing
            }
        } notice: {
            switch model.phase {
            case .failed(let failure):
                ExplanationView(DiagnosticsWords.explanation(of: failure))
                    .accessibilityIdentifier("diagnostics.failure")
            case .collecting(let step):
                WaitingLine(DiagnosticsWords.step(step, machine: model.machineName))
                    .accessibilityIdentifier("diagnostics.step")
            case .choosing, .saved:
                EmptyView()
            }
        } buttons: {
            buttons
        }
        .task { await model.load() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("diagnostics.sheet")
    }

    private var isCollecting: Bool {
        if case .collecting = model.phase { true } else { false }
    }

    @ViewBuilder private var choosing: some View {
        PageTitle(
            title: String(localized: "Collect Diagnostics", bundle: .module),
            lead: String(
                localized: "One archive of text on this Mac, to attach to an issue on GitHub.", bundle: .module),
            font: .title2)
        Form {
            Picker(selection: machine) {
                Text("None", bundle: .module).tag(VirtualMachineID?.none)
                ForEach(model.plan?.machines ?? []) { machine in
                    Text(verbatim: machine.name).tag(Optional(machine.id))
                }
            } label: {
                Text("Machine", bundle: .module)
            }
            .accessibilityIdentifier("diagnostics.machine")
            Picker(selection: window) {
                ForEach(DiagnosticsRequest.windows, id: \.self) { window in
                    Text(verbatim: DiagnosticsWords.window(window)).tag(window)
                }
            } label: {
                Text("Logs from", bundle: .module)
            }
            .accessibilityIdentifier("diagnostics.window")
            LabeledContent {
                ValueStack {
                    ForEach(DiagnosticsPart.allCases, id: \.self) { part in
                        toggle(part)
                    }
                    DisclosureGroup {
                        contents
                    } label: {
                        Text("What each one holds", bundle: .module)
                            .accessibilityIdentifier("diagnostics.contents")
                    }
                }
            } label: {
                Text("Includes", bundle: .module)
            }
            LabeledContent {
                ValueStack {
                    Toggle(isOn: $model.hidesPersonalDetails) {
                        Text("Hide personal details", bundle: .module)
                    }
                    .accessibilityIdentifier("diagnostics.hidePersonalDetails")
                    if model.plan?.namesKnown == false {
                        ProblemLabel(DiagnosticsWords.personalNote(namesKnown: false), severity: .warning)
                    } else {
                        FormDetail(DiagnosticsWords.personalNote(namesKnown: true))
                    }
                }
            } label: {
                Text("Privacy", bundle: .module)
            }
        }
        .dialogForm()
        .disabled(isCollecting)
    }

    @ViewBuilder private func toggle(_ part: DiagnosticsPart) -> some View {
        Toggle(isOn: Binding(get: { model.isOn(part) }, set: { model.set(part, on: $0) })) {
            Text(verbatim: DiagnosticsWords.title(of: part, machine: model.machineName))
        }
        .disabled(!model.isAvailable(part))
        .help(Text(verbatim: detail(part)))
        .accessibilityIdentifier("diagnostics.part.\(part.rawValue)")
        if let reason = model.plan?.row(part)?.reason {
            FormDetail(reason.description(in: .app))
        }
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(DiagnosticsPart.allCases, id: \.self) { part in
                holds(DiagnosticsWords.title(of: part, machine: model.machineName), detail(part))
            }
            holds(
                String(localized: "Never in the archive", bundle: .module),
                String(
                    localized:
                        "Images of any kind, disks, memory, TPM and NVRAM, clipboard and typed text, workspace and share contents, keys, tokens and passwords.",
                    bundle: .module)
            )
            .accessibilityIdentifier("diagnostics.never")
        }
        .padding(.top, 4)
    }

    private func holds(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
            FormDetail(detail)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func saved(_ url: URL, bytes: Int, leftOut: [DiagnosticsLeftOut]) -> some View {
        PageTitle(
            title: String(localized: "Diagnostics Saved", bundle: .module),
            lead: String(localized: "Look at it before you attach it to a GitHub issue.", bundle: .module),
            font: .title2)
        Form {
            LabeledContent {
                Text(verbatim: url.lastPathComponent)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("diagnostics.saved")
            } label: {
                Text("File", bundle: .module)
            }
            LabeledContent {
                Text(verbatim: Formats.fileSize(UInt64(max(bytes, 0))))
            } label: {
                Text("Size", bundle: .module)
            }
            if !leftOut.isEmpty {
                LabeledContent {
                    ValueStack {
                        ForEach(leftOut, id: \.self) { item in
                            holds(item.what, item.why)
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("diagnostics.leftOut")
                } label: {
                    Text("Left out", bundle: .module)
                }
            }
        }
        .dialogForm()
    }

    // Save… is the default while it can save; Show in Finder once it saved. Escape cancels or closes.
    @ViewBuilder private var buttons: some View {
        switch model.phase {
        case .choosing, .failed:
            Button(role: .cancel) {
                dismiss()
            } label: {
                Text("Cancel", bundle: .module)
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("diagnostics.cancel")
            Button {
                save()
            } label: {
                Text("Save…", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(model.canSave ? KeyboardShortcut.defaultAction : nil)
            .disabled(!model.canSave)
            .accessibilityIdentifier("diagnostics.save")
        case .collecting:
            Button(role: .cancel) {
                model.cancel()
            } label: {
                Text("Cancel", bundle: .module)
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("diagnostics.cancelCollection")
        case .saved(let url, _, _):
            Button {
                dismiss()
            } label: {
                Text("Done", bundle: .module)
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("diagnostics.done")
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: {
                Text("Show in Finder", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("diagnostics.showInFinder")
        }
    }

    private var machine: Binding<VirtualMachineID?> {
        Binding(get: { model.machine }, set: { id in Task { await model.choose(machine: id) } })
    }

    private var window: Binding<Duration> {
        Binding(get: { model.window }, set: { window in Task { await model.choose(window: window) } })
    }

    private func detail(_ part: DiagnosticsPart) -> String {
        model.plan?.row(part)?.detail ?? DiagnosticsWords.asking
    }

    // The save panel on the sheet, named by the request's date.
    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = model.prepareSave()
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        let model = model
        let saved = { (response: NSApplication.ModalResponse) in
            guard response == .OK, let url = panel.url else { return }
            Task { await model.save(to: url) }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: saved)
        } else {
            saved(panel.runModal())
        }
    }
}
