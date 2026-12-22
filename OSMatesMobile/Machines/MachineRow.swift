import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

struct MachineRow: View {
    let machine: MachineSummary
    // Nil for a placeholder.
    let reference: MachineReference?
    let isStale: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.backgroundProminence) private var prominence

    // Gray can't be read on the selected row's color.
    private var quiet: HierarchicalShapeStyle { prominence == .increased ? .primary : .secondary }

    var body: some View {
        HStack {
            // At the largest sizes the words need the width.
            if !typeSize.isAccessibilitySize {
                MachineThumbnail(machine: machine, reference: reference)
            }
            VStack(alignment: .leading) {
                Text(verbatim: machine.name)
                    .font(.headline)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                MachineStatusLabel(machine: machine)
                    .font(.subheadline)
                    .foregroundStyle(quiet)
                if let kind = machine.kind {
                    Text(verbatim: kind)
                        .font(.subheadline)
                        .foregroundStyle(quiet)
                }
                // What an agent did when the Mac was last seen says nothing about now.
                if let agent = machine.agent, !isStale {
                    Text(verbatim: agent.status)
                        .font(.subheadline)
                        .foregroundStyle(quiet)
                }
                if let place = machine.place {
                    Text(verbatim: place)
                        .font(.subheadline)
                        .foregroundStyle(quiet)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct MachineThumbnail: View {
    let machine: MachineSummary
    let reference: MachineReference?
    @Environment(AppModel.self) private var app
    @ScaledMetric(relativeTo: .headline) private var width = 72

    private var picture: UIImage? {
        guard machine.state.isOn, let reference else { return nil }
        return app.library.pictures.png(of: reference).flatMap(UIImage.init(data:))
    }

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .aspectRatio(CGSize(width: 16, height: 10), contentMode: .fit)
            .overlay {
                if let picture {
                    Image(uiImage: picture).resizable().scaledToFill()
                } else {
                    Image(systemName: "desktopcomputer").foregroundStyle(.secondary)
                }
            }
            .clipShape(.rect(corners: .concentric(minimum: 6), isUniform: true))
            // A white screen has no edge of its own in a light list.
            .overlay { ConcentricRectangle(corners: .concentric(minimum: 6), isUniform: true).stroke(.separator) }
            .frame(width: width)
            .accessibilityHidden(true)
            .task(id: Need(mark: reference.flatMap { app.library.mark(of: $0) }, isOn: machine.state.isOn)) {
                guard let reference, machine.state.isOn else { return }
                await app.library.pictures.load(reference)
            }
    }

    private struct Need: Hashable {
        var mark: ReadMark?
        var isOn: Bool
    }
}
