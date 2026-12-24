import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

// Why a page has nothing to show.
struct PageWords {
    var title: LocalizedStringResource
    var detail: String
    var symbol = "exclamationmark.triangle"

    init(_ title: LocalizedStringResource, _ detail: String, symbol: String = "exclamationmark.triangle") {
        (self.title, self.detail, self.symbol) = (title, detail, symbol)
    }
}

@MainActor extension MacFailure {
    // `mac` is nil once the person removed it.
    func text(mac: PairedMac?) -> String {
        mac.map { MacNotice(self, mac: $0).text(mac: $0.name) } ?? text(mac: "")
    }
}

struct ProblemView<Actions: View>: View {
    let words: PageWords
    @ViewBuilder let actions: Actions

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(words.title)
            } icon: {
                Image(systemName: words.symbol)
            }
        } description: {
            Text(verbatim: words.detail)
        } actions: {
            Group { actions }.pageActions()
        }
    }
}
