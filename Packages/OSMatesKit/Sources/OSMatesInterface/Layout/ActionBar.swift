import SwiftUI

// A sheet's or a page's floating buttons, the prominent one trailing, with a status or a switch at the leading side.
// It goes in a `safeAreaBar`, so it has no divider and no background (ADR-0231).
struct ActionBar<Leading: View, Buttons: View>: View {
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder let buttons: () -> Buttons

    var body: some View {
        HStack(spacing: 16) {
            leading()
            Spacer(minLength: 0)
            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    buttons()
                }
                .buttonStyle(.glass)
            }
            .controlSize(.extraLarge)
            .fixedSize()
        }
        .scenePadding([.horizontal, .bottom])
    }
}

extension ActionBar where Leading == EmptyView {
    init(@ViewBuilder buttons: @escaping () -> Buttons) {
        self.init(leading: { EmptyView() }, buttons: buttons)
    }
}
