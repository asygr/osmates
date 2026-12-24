import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Connect to a Mac…: this Mac picks the other, which has Pair a Mac… open. Both show a number to compare, or this one a
// code to type there. A typed name or address reaches it over the person's VPN (ADR-0151 points 4 and 5, ADR-0279). Its buttons only dismiss: the presenter's onDismiss ends the attempt, however it closes.
public struct ConnectToMacSheet: View {
    @Environment(PairingModel.self) private var pairing
    @Environment(NearbyMacsModel.self) private var nearby
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var chosen: String?

    public init() {}

    public var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            if let joining = pairing.joining {
                progress(joining)
            } else {
                choose
            }
        } buttons: {
            buttons
        }
        // Done is the default once it ended; Cancel answers Escape before.
        .onExitCommand(perform: isDone ? { dismiss() } : nil)
        .task { await nearby.follow() }
        // A Mac that stops announcing itself is no longer the one Connect reaches.
        .onChange(of: nearby.names) { _, names in
            if let chosen, !names.contains(chosen) {
                self.chosen = nil
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("connect.sheet")
    }

    @ViewBuilder private var choose: some View {
        title(String(localized: "Open Pair a Mac there first, in Settings > Remote.", bundle: .module))
        if nearby.isLocalNetworkDenied {
            Warning(
                Text(
                    "OSMates can’t use the local network, so it can’t find Macs nearby. Turn on OSMates in System Settings > Privacy & Security > Local Network.",
                    bundle: .module)
            )
            .accessibilityIdentifier("connect.localNetwork")
        } else if nearby.names.isEmpty {
            WaitingLine(String(localized: "Looking for Macs on this network…", bundle: .module))
                .accessibilityIdentifier("connect.looking")
        } else {
            ChoiceList(
                label: String(localized: "Nearby", bundle: .module),
                choices: nearby.names.map {
                    ChoiceList.Choice(
                        id: $0, title: $0, detail: String(localized: "On this network", bundle: .module),
                        symbol: "macmini")
                }, selection: $chosen
            )
            .accessibilityIdentifier("connect.list")
        }
        Form {
            // The other way for a Mac that isn't listed, such as one the person's VPN reaches.
            TextField(text: $address, prompt: Text("studio.local or 100.64.0.2", bundle: .module)) {
                nearby.names.isEmpty ? Text("Address", bundle: .module) : Text("Or address", bundle: .module)
            }
            .onSubmit(connect)
            .accessibilityIdentifier("connect.address")
        }
        .dialogForm()
    }

    @ViewBuilder private func progress(_ joining: PairingModel.Joining) -> some View {
        switch joining {
        case .connecting:
            title()
            WaitingLine(String(localized: "Connecting…", bundle: .module))
                .accessibilityIdentifier("connect.connecting")
        case .code(let code, let host, let fingerprint):
            PageTitle(
                title: String(localized: "Pair with “\(host)”", bundle: .module),
                lead: String(localized: "Type this code on “\(host)”.", bundle: .module), font: .title2)
            Text(Self.spaced(code))
                .font(.largeTitle.bold().monospacedDigit())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("connect.code")
            PairingKeyNote(key: fingerprint.short, mac: host)
        case .confirm(let host, let name):
            PageTitle(
                title: String(localized: "Did “\(host)” say it paired with “\(name)”?", bundle: .module),
                lead: String(
                    localized: "Keep the pairing only if it did: then this Mac reaches its machines.",
                    bundle: .module),
                font: .title2
            )
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("connect.question")
        case .compare(let digits):
            title(
                String(
                    localized: "The other Mac asks to allow this one. Continue only if both show this number.",
                    bundle: .module))
            Text(verbatim: DeviceWords.grouped(digits))
                .font(.largeTitle.monospacedDigit())
                .frame(maxWidth: .infinity)
                .accessibilityLabel(Text("Number", bundle: .module))
                .accessibilityValue(Text(verbatim: digits.map(String.init).joined(separator: " ")))
                .accessibilityIdentifier("connect.digits")
        case .allowing:
            title()
            WaitingLine(String(localized: "Choose Allow on the other Mac…", bundle: .module))
                .accessibilityIdentifier("connect.allowing")
        case .kept(let name):
            PageTitle(
                title: String(localized: "Paired with “\(name)”", bundle: .module),
                lead: String(localized: "Its machines show under Remote Macs in the library.", bundle: .module),
                font: .title2
            )
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("connect.kept")
        case .failed(let explanation):
            title()
            Warning(Text(verbatim: explanation.shown.description))
                .accessibilityIdentifier("connect.failed")
        }
    }

    private func title(_ lead: String? = nil) -> PageTitle {
        PageTitle(title: String(localized: "Connect to a Mac", bundle: .module), lead: lead, font: .title2)
    }

    // Read in two halves, and still the six digits when VoiceOver reads them or the person copies them.
    static func spaced(_ code: String) -> AttributedString {
        var text = AttributedString(code)
        if code.count > 3 {
            let third = text.index(text.startIndex, offsetByCharacters: 2)
            text[third..<text.index(afterCharacter: third)].kern = 12
        }
        return text
    }

    @ViewBuilder private var buttons: some View {
        switch pairing.joining {
        case .kept?, .failed?:
            Button {
                dismiss()
            } label: {
                Text("Done", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("connect.close")
        case .confirm?:
            cancel
            // Neither leads: the person answers what the other Mac said.
            Button {
                Task { await pairing.confirm(false) }
            } label: {
                Text("It Didn’t", bundle: .module)
            }
            .accessibilityIdentifier("connect.decline")
            Button {
                Task { await pairing.confirm(true) }
            } label: {
                Text("It Did", bundle: .module)
            }
            .accessibilityIdentifier("connect.keep")
        case .compare?:
            cancel
            // It doesn't lead, so that a comparison comes first.
            Button {
                Task { await pairing.digitsMatch() }
            } label: {
                Text("Numbers Match", bundle: .module)
            }
            .accessibilityIdentifier("connect.match")
        case .connecting?, .code?, .allowing?:
            cancel
        case nil:
            cancel
            Button(action: connect) {
                Text("Connect", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(target == nil)
            .accessibilityIdentifier("connect.connect")
        }
    }

    private var isDone: Bool {
        switch pairing.joining {
        case .kept?, .failed?: true
        default: false
        }
    }

    private var cancel: some View {
        Button(role: .cancel) {
            dismiss()
        } label: {
            Text("Cancel", bundle: .module)
        }
        .keyboardShortcut(.cancelAction)
        .accessibilityIdentifier("connect.close")
    }

    // What the person typed wins over the Mac they picked.
    private var target: String? {
        let typed = address.trimmingCharacters(in: .whitespaces)
        return typed.isEmpty ? chosen.map { "bonjour:\($0)" } : typed
    }

    private func connect() {
        guard let target else { return }
        Task { await pairing.join(target) }
    }
}
