import AppKit
import SwiftUI
import UniformTypeIdentifiers

// The program's own icon, or its app's.
struct ClientIcon: View {
    static let inRow: CGFloat = 32
    static let inHeading: CGFloat = 56
    let executable: String?
    var size = Self.inRow

    var body: some View {
        Image(nsImage: Self.icon(executable))
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    // A command-line tool may come in an app without an icon, as Claude Code does.
    static func icon(_ executable: String?) -> NSImage {
        if let app = executable?.range(of: ".app/Contents/MacOS/").flatMap({ executable?[..<$0.lowerBound] }) {
            let path = app + ".app"
            let info = Bundle(path: path)?.infoDictionary
            if info?["CFBundleIconFile"] != nil || info?["CFBundleIconName"] != nil {
                return NSWorkspace.shared.icon(forFile: path)
            }
        }
        return NSWorkspace.shared.icon(for: .unixExecutable)
    }
}
