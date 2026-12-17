import AppKit
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// The Agent Question window's and the grant editor's scopes, in the domain's order, each switch read as its whole
// sentence; with `lasting`, a scope given already shows until when (ADR-0077 point 7, ADR-0107 point 4).
struct ScopeToggles: View {
    let offered: [AgentScope]
    let administrator: String?
    @Binding var scopes: Set<AgentScope>
    var lasting: [AgentScope: PermissionsModel.Lasting] = [:]

    var body: some View {
        VStack(spacing: 12) {
            ForEach(offered, id: \.self) { scope in
                Toggle(isOn: $scopes.contains(scope)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: AgentWords.scope(scope, administrator: administrator))
                        if let lasting = lasting[scope], scopes.contains(scope) {
                            Text(verbatim: AgentWords.lasting(lasting))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityIdentifier("scope.\(scope.rawValue)")
            }
        }
        .toggleStyle(.switch)
    }
}

extension Binding where Value == Set<AgentScope> {
    fileprivate func contains(_ scope: AgentScope) -> Binding<Bool> {
        Binding<Bool> {
            wrappedValue.contains(scope)
        } set: { isOn in
            if isOn {
                wrappedValue.insert(scope)
            } else {
                wrappedValue.remove(scope)
            }
        }
    }
}

// How long what is allowed lasts. One length alone is a line, since there is nothing to choose.
struct GrantDurationPicker: View {
    let durations: [GrantDuration]
    @Binding var duration: GrantDuration?
    let identifier: String

    var body: some View {
        if durations.count > 1 {
            Picker(selection: $duration) {
                ForEach(durations, id: \.self) { duration in
                    Text(verbatim: AgentWords.duration(duration)).tag(GrantDuration?.some(duration))
                }
            } label: {
                Text("For", bundle: .module)
                    .accessibilityLabel(Text("Duration", bundle: .module))
            }
            .pickerStyle(.segmented)
            .controlSize(.large)
            .fixedSize()
            .accessibilityIdentifier(identifier)
        } else if let only = durations.first {
            Text(verbatim: AgentWords.only(only))
                .accessibilityIdentifier(identifier)
        }
    }
}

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
