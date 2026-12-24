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
        if let executable, let end = executable.range(of: ".app/Contents/MacOS/")?.lowerBound {
            let app = executable[..<end] + ".app"
            let info = Bundle(path: String(app))?.infoDictionary
            if info?["CFBundleIconFile"] != nil || info?["CFBundleIconName"] != nil {
                return NSWorkspace.shared.icon(forFile: String(app))
            }
        }
        return NSWorkspace.shared.icon(for: .unixExecutable)
    }
}
