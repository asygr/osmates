import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

struct MachineRow: View {
    let machine: MachineSummary
    // Nil for a placeholder.
    let reference: MachineReference?
    let isStale: Bool
    var isSelected = false
    var job: MacJob?
    @Environment(\.dynamicTypeSize) private var typeSize

    // Secondary text on the selected row's color can't be read, and a sidebar's row isn't told its prominence.
    private var quiet: HierarchicalShapeStyle { isSelected ? .primary : .secondary }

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
                if let job, job.isRunning {
                    Text(verbatim: job.status)
                        .font(.subheadline)
                        .foregroundStyle(quiet)
                    JobProgressView(progress: job.progress)
                        .tint(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.rowAccent))
                } else {
                    MachineStatusLabel(machine: machine)
                        .font(.subheadline)
                        .foregroundStyle(quiet)
                    if let job, job.hasFailed {
                        Text(verbatim: job.failedTitle)
                            .font(.subheadline)
                            .foregroundStyle(quiet)
                    }
                }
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
                    Text(verbatim: place.title)
                        .font(.subheadline)
                        .foregroundStyle(quiet)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityInputLabels([Text(verbatim: machine.name)])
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
