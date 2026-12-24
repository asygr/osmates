import SwiftUI

extension View {
    // For the buttons inside a ContentUnavailableView, which makes them small whatever is set around it.
    func pageActions() -> some View { buttonStyle(.bordered).controlSize(.large) }
}
