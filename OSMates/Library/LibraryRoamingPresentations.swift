import OSMatesDomain
import OSMatesInterface
import OSMatesPresentation
import SwiftUI

// What roaming shows over the library window: File > Move Machine Here…, a store's recovery key offered once this Mac's
// own offer and the creator are gone, and a store's rollback told while the app is in front (ADR-0260 points 6, 15
// and 23).
struct LibraryRoamingPresentations: ViewModifier {
    @Environment(LibraryModel.self) private var model
    @Environment(WindowRequests.self) private var requests
    @Environment(SettingsNavigation.self) private var settings
    @Environment(\.openWindow) private var openWindow
    // The creator or this Mac's own recovery key offer shows.
    let asksElsewhere: Bool
    let perform: (RecoveryAction) -> Void
    @State private var offer: StoreRecoveryOffer?
    @State private var wantsOwnKey = false
    @State private var createsOwnKey = false

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Bindable(requests).showsMoveHereSheet) {
                MoveHereSheet(
                    model: MoveHereModel(library: model), ask: { await Confirmation.forcedMove($0) }, perform: perform)
            }
            .sheet(
                isPresented: Binding(get: { offer != nil }, set: { if !$0 { offer = nil } }),
                onDismiss: {
                    if wantsOwnKey {
                        wantsOwnKey = false
                        createsOwnKey = true
                    }
                }
            ) {
                if let offer {
                    StoreRecoveryOfferSheet(offer: offer) { wantsOwnKey = true }
                }
            }
            .sheet(isPresented: $createsOwnKey) {
                RecoveryKeySheet()
            }
            .alert(
                model.rollback?.title ?? "",
                isPresented: Binding(get: { model.rollback != nil }, set: { if !$0 { model.rollback = nil } }),
                presenting: model.rollback
            ) { _ in
                Button("OK", role: .cancel) {}
                    .keyboardShortcut(.defaultAction)
                Button(RecoveryAction.roamingSettings(store: nil).title()) { settings.show(.roaming, with: openWindow) }
            } message: { notice in
                Text(verbatim: notice.body)
            }
            .onChange(of: model.storeRecoveryOffer, initial: true) { offerStoreKey() }
            .onChange(of: asksElsewhere) { offerStoreKey() }
    }

    private func offerStoreKey() {
        guard !asksElsewhere, offer == nil, !createsOwnKey, let next = model.storeRecoveryOffer else { return }
        offer = next
    }
}
