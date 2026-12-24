import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Add iPhone or iPad…: a code for the device's camera, or this Mac's address to type there. Pair a Mac… has no code. The
// device's question takes its place.
public struct AddDeviceSheet: View {
    @Environment(PairedDevicesModel.self) private var devices
    @Environment(\.dismiss) private var dismiss
    @State private var method: DevicePairingMethod
    private let isMac: Bool

    public init(isMac: Bool = false) {
        self.isMac = isMac
        _method = State(initialValue: isMac ? .compare : .scan)
    }

    public var body: some View {
        Group {
            if case .question(let question)? = devices.adding {
                DeviceQuestionView(question, isWindow: false, failure: devices.problem(with: question)) { allow in
                    await devices.answer(question, allow: allow)
                    // A paired device's question, which has no digits, isn't what this sheet waits for.
                    if !allow, question.digits != nil, case .over? = devices.adding { dismiss() }
                }
                .id(question.id)
            } else {
                page
            }
        }
        .task(id: method) { await devices.add(by: method) }
    }

    private var page: some View {
        SheetPage(width: SheetWidth.narrow) {
            content
        } leading: {
            if !isMac, case .window? = devices.adding {
                Button {
                    method = method == .scan ? .compare : .scan
                } label: {
                    method == .scan
                        ? Text("Compare a Number Instead", bundle: .module)
                        : Text("Show a Code Instead", bundle: .module)
                }
                .accessibilityIdentifier("addDevice.method")
            }
        } buttons: {
            buttons
        }
        .onExitCommand { dismiss() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("addDevice.sheet")
    }

    @ViewBuilder private var content: some View {
        switch devices.adding {
        case .opening?, .question?, nil:
            title()
            WaitingLine(String(localized: "Getting ready…", bundle: .module))
        case .window(let window)?:
            if let link = window.link {
                title(
                    String(
                        localized: "In OSMates on the device, choose Add a Mac and scan this code.", bundle: .module))
                if let code = PasskeySheet.code(link.text) {
                    Image(decorative: code, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .aspectRatio(1, contentMode: .fit)
                        .frame(maxWidth: 240, maxHeight: 240)
                        .frame(maxWidth: .infinity)
                        .accessibilityElement()
                        .accessibilityLabel(Text("Code to scan with the iPhone or iPad", bundle: .module))
                        .accessibilityIdentifier("addDevice.code")
                }
                FormDetail(
                    String(localized: "The code works once, until \(time(window.expiresAt)).", bundle: .module))
            } else {
                title(
                    isMac
                        ? String(
                            localized:
                                "On the other Mac, choose Connect to a Mac… in Settings > Remote, then pick this Mac or type an address of it.",
                            bundle: .module)
                        : String(
                            localized:
                                "In OSMates on the device, choose Add a Mac, then Enter Address Instead, and type an address of this Mac.",
                            bundle: .module))
                Form {
                    ForEach(window.addresses, id: \.self) { address in
                        CopyableRow(
                            label: Text(verbatim: label(address.kind)), text: address.text,
                            identifier: "addDevice.address.\(address.kind.rawValue)")
                    }
                }
                .dialogForm()
                FormDetail(
                    String(
                        localized:
                            "Both screens then show a number to compare. This Mac waits until \(time(window.expiresAt)).",
                        bundle: .module))
            }
            if let failure = devices.answerFailure {
                ExplanationView(Explanation(failure.error))
                    .accessibilityIdentifier("addDevice.answerFailed")
            }
        case .added(let name)?:
            title(String(localized: "“\(name)” can use this Mac now.", bundle: .module))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("addDevice.added")
        case .over?:
            title()
            Warning(Text("No device was added.", bundle: .module))
                .accessibilityIdentifier("addDevice.over")
        case .failed(let error)?:
            title()
            ExplanationView(Explanation(error))
                .accessibilityIdentifier("addDevice.failed")
        }
    }

    @ViewBuilder private var buttons: some View {
        switch devices.adding {
        case .added?:
            Button {
                dismiss()
            } label: {
                Text("Done", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("addDevice.close")
        default:
            Button(role: .cancel) {
                dismiss()
            } label: {
                Text("Cancel", bundle: .module)
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("addDevice.close")
            if canTryAgain {
                Button {
                    Task { await devices.add(by: method) }
                } label: {
                    Text("Try Again", bundle: .module)
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("addDevice.again")
            }
        }
    }

    private var canTryAgain: Bool {
        switch devices.adding {
        case .over?, .failed?: true
        default: false
        }
    }

    private func title(_ lead: String? = nil) -> PageTitle {
        PageTitle(
            title: isMac
                ? String(localized: "Pair a Mac", bundle: .module)
                : String(localized: "Add iPhone or iPad", bundle: .module), lead: lead, font: .title2)
    }

    private func label(_ kind: ReachableAddress.Kind) -> String {
        switch kind {
        case .localName: String(localized: "Name", bundle: .module)
        case .localNetwork: String(localized: "This Network", bundle: .module)
        case .vpn: String(localized: "VPN", bundle: .module)
        }
    }

    private func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
}
