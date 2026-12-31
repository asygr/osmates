import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// A machine's status as a word with its symbol; VoiceOver reads the overlays after the word.
public struct MachineStatusLabel: View {
    private let status: MachineStatus
    private let system: GuestOperatingSystem?

    public init(_ status: MachineStatus, system: GuestOperatingSystem? = nil) {
        self.status = status
        self.system = system
    }

    public var body: some View {
        let title = status.title(system: system)
        Label {
            Text(verbatim: title)
        } icon: {
            Image(systemName: status.symbolName)
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: status.details))
    }
}
