import AppKit
import SwiftUI

// The program's own icon, or its app's.
struct ClientIcon: View {
    static let inRow: CGFloat = 32
    static let inHeading: CGFloat = 56
    let executable: String?
    var size = Self.inRow

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: Self.iconPath(executable)))
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    static func iconPath(_ executable: String?) -> String {
        guard let executable else { return "/System/Applications/Utilities/Terminal.app" }
        if let range = executable.range(of: ".app/Contents/MacOS/") {
            return String(executable[..<range.lowerBound]) + ".app"
        }
        return executable
    }
}
