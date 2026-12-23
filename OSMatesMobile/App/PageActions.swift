import SwiftUI

extension View {
    // The buttons of a page that has nothing else: as text alone they are too low to press.
    func pageActions() -> some View { buttonStyle(.bordered).controlSize(.large) }
}
