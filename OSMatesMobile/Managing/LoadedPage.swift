import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

// A page that can't show anything because the Mac said no or didn't answer.
struct NotReadView: View {
    let failure: MacFailure
    let macName: String
    let again: () async -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Can’t Read This", systemImage: "exclamationmark.triangle")
        } description: {
            if case .refused(let problem) = failure {
                Text(verbatim: problem.text)
            } else {
                Text("“\(macName)” didn’t answer.")
            }
        } actions: {
            Group {
                Button("Try Again") { Task { await again() } }
            }
            .pageActions()
        }
    }
}

extension Binding {
    // For an alert about a value.
    @MainActor func isPresent<Wrapped: Sendable>() -> Binding<Bool> where Value == Wrapped? {
        Binding<Bool> {
            wrappedValue != nil
        } set: {
            if !$0 { wrappedValue = nil }
        }
    }
}

extension View {
    // Under the title while the Mac is away: when what the page shows was read.
    func saysWhenRead(from macID: String) -> some View { modifier(SaysWhenRead(macID: macID)) }

    // A field in a labeled row. At the largest sizes a narrow row puts it under its label.
    func besideLabel() -> some View { modifier(BesideLabel()) }

    // A sheet of a few rows. At the largest sizes they need its whole height.
    func halfHighSheet() -> some View { modifier(HalfHighSheet()) }
}

private struct SaysWhenRead: ViewModifier {
    let macID: String
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        let text = app.library.mac(macID).flatMap { MacSection($0).lastUpdatedText }
        content.navigationSubtitle(Text(verbatim: text ?? ""))
    }
}

private struct BesideLabel: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var width

    func body(content: Content) -> some View {
        content.multilineTextAlignment(typeSize.isAccessibilitySize && width == .compact ? .leading : .trailing)
    }
}

private struct HalfHighSheet: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        content.presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
    }
}

struct ScreenPicture: View {
    let picture: UIImage
    // On an iPad a picture as wide as the page would push everything else off it.
    @ScaledMetric private var height = 320

    var body: some View {
        Image(uiImage: picture)
            .resizable()
            .scaledToFit()
            .clipShape(.rect(corners: .concentric(minimum: 12), isUniform: true))
            .frame(maxWidth: .infinity, maxHeight: height)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
    }
}
