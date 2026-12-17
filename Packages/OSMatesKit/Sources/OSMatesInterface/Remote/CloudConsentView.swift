import OSMatesDomain
import SwiftUI

// A cloud client the person signed in for on the tailnet page, asking for this Mac: the name it gave, the host its codes
// go to, where its details came from, the profile it gets and the passkey that asked. Don't Allow takes Escape and
// nothing takes Return, so a habit never allows (ADR-0194).
public struct CloudConsentView: View {
    private let consent: CloudConsent
    private let others: Int
    private let answer: @MainActor (Bool) async -> Void
    @State private var isAnswering = false

    public init(_ consent: CloudConsent, others: Int, answer: @escaping @MainActor (Bool) async -> Void) {
        self.consent = consent
        self.others = others
        self.answer = answer
    }

    public static func title(of consent: CloudConsent) -> String {
        String(localized: "Allow “\(consent.client.name)” to use OSMates?", bundle: .module)
    }

    public var body: some View {
        SheetPage(width: SheetWidth.narrow, isWindow: true) {
            SymbolTitle(
                symbol: "globe", title: Self.title(of: consent),
                lead: String(localized: "Asked from \(consent.passkey)", bundle: .module)
            )
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("cloudConsent.title")
            Form {
                LabeledContent {
                    Text(verbatim: consent.client.redirectHost)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("cloudConsent.redirectHost")
                } label: {
                    Text("Codes go to", bundle: .module)
                }
                if let host = consent.client.documentHost {
                    LabeledContent {
                        Text(verbatim: host)
                            .textSelection(.enabled)
                    } label: {
                        Text("Details from", bundle: .module)
                    }
                }
                LabeledContent {
                    Text(verbatim: consent.profile.title)
                } label: {
                    Text("Tools", bundle: .module)
                }
            }
            .dialogForm()
            if consent.client.localhostOnly {
                Warning(
                    Text(
                        "It sends its codes only to a computer’s own address, which any program there can take. Allow it only if you started this on that computer.",
                        bundle: .module))
            }
            FormDetail(
                String(
                    localized:
                        "The name is what the client calls itself. Allow it only if you just added OSMates as a connector there and its codes go where you expect. It asks you again before it uses a machine.",
                    bundle: .module))
        } leading: {
            if others > 0 {
                Text("^[\(others) more client](inflect: true) waiting", bundle: .module)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("cloudConsent.waiting")
            }
        } buttons: {
            // Two equal buttons: neither answer is the easy one.
            Group {
                Button(String(localized: "Don’t Allow", bundle: .module), role: .cancel) { send(false) }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("cloudConsent.deny")
                Button(String(localized: "Allow", bundle: .module)) { send(true) }
                    .accessibilityIdentifier("cloudConsent.allow")
            }
            .disabled(isAnswering)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cloudConsent.window")
    }

    private func send(_ allow: Bool) {
        isAnswering = true
        Task {
            await answer(allow)
            isAnswering = false
        }
    }
}
