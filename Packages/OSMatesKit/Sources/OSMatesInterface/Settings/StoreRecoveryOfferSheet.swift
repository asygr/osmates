import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// A store's recovery key another Mac chose, offered while this Mac has no key of its own: its machines that don't roam
// would open with it too. Not Now puts it off until another key comes; Create My Own… ends it (ADR-0260 point 15).
public struct StoreRecoveryOfferSheet: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    private let offer: StoreRecoveryOffer
    private let createOwn: () -> Void
    @State private var resealing: RecoveryKeyResealing?
    @State private var problem: (any Error)?
    @State private var isSending = false

    public init(offer: StoreRecoveryOffer, createOwn: @escaping () -> Void) {
        self.offer = offer
        self.createOwn = createOwn
    }

    public var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            SymbolTitle(
                symbol: "key",
                title: String(localized: "Use “\(offer.store)”’s recovery key on this Mac?", bundle: .module),
                lead: String(
                    localized:
                        "Another Mac of the store chose it, in roster \(offer.roster). This Mac has no key of its own, so its machines that don’t roam would open with that one too.",
                    bundle: .module))
            if let problem {
                ExplanationView(Explanation(problem))
                    .accessibilityIdentifier("recoveryKey.storeOffer.problem")
            }
            if let notResealed = resealing?.notResealed, !notResealed.isEmpty {
                Warning(
                    Text(
                        "The TPM key of \(notResealed.formatted(.list(type: .and))) keeps the recovery key it had: this Mac couldn’t open or write it.",
                        bundle: .module))
            }
        } leading: {
            if isSending {
                WaitingSpinner(label: String(localized: "Sealing the machines to the store’s key", bundle: .module))
            }
        } buttons: {
            if resealing != nil {
                Button(String(localized: "Done", bundle: .module)) { dismiss() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("recoveryKey.storeOffer.done")
            } else {
                Button(String(localized: "Not Now", bundle: .module), role: .cancel) {
                    dismiss()
                    Task { await library.putOff(offer) }
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isSending)
                .accessibilityIdentifier("recoveryKey.storeOffer.notNow")
                Button(String(localized: "Create My Own…", bundle: .module)) {
                    dismiss()
                    createOwn()
                }
                .buttonStyle(.glass)
                .disabled(isSending)
                .accessibilityIdentifier("recoveryKey.storeOffer.createOwn")
                Button(String(localized: "Use Store’s Key", bundle: .module)) {
                    Task {
                        isSending = true
                        defer { isSending = false }
                        do {
                            let resealed = try await library.useStoreRecoveryKey(offer)
                            if resealed.notResealed.isEmpty { dismiss() } else { resealing = resealed }
                        } catch {
                            problem = error
                        }
                    }
                }
                .buttonStyle(.glassProminent)
                .disabled(isSending)
                .accessibilityIdentifier("recoveryKey.storeOffer.use")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recoveryKey.storeOffer")
    }
}
