import SwiftUI

// A control and the lines under it, in one value cell of a columns form.
struct ValueStack<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            content()
        }
        .padding(.bottom, 4)
    }
}

// A detail line in a columns form's value cell: its small ideal width keeps a long line from widening the form, and it
// wraps to the value column at layout.
struct FormDetail: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(verbatim: text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(idealWidth: 240, maxWidth: .infinity, alignment: .leading)
    }
}
