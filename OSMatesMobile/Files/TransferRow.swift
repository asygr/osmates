import CoreTransferable
import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI
import UniformTypeIdentifiers

struct TransferRow: View {
    let transfer: FileTransfers.Transfer
    let transfers: FileTransfers
    let mac: PairedMac?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At the largest sizes the words need the width.
        let layout =
            typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
            Label {
                VStack(alignment: .leading) {
                    Text(verbatim: transfer.name).lineLimit(2).truncationMode(.middle)
                    if transfer.state == .running { ProgressView(value: transfer.progress.fraction) }
                    Text(verbatim: transfer.status(mac: mac))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            } icon: {
                Image(systemName: symbol).foregroundStyle(isFailed ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
                    .accessibilityHidden(true)
            }
            if !typeSize.isAccessibilitySize { Spacer() }
            HStack {
                switch transfer.state {
                case .waiting, .running: remove("Cancel")
                case .arrived(let url):
                    ShareLink(item: url) { icon("Share", "square.and.arrow.up") }
                    remove("Remove")
                case .failed:
                    if transfer.canRetry {
                        Button {
                            transfers.retry(transfer.id)
                        } label: {
                            icon("Try Again", "arrow.clockwise")
                        }
                    }
                    remove("Remove")
                }
            }
            .buttonStyle(.borderless)
        }
    }

    private var isFailed: Bool { if case .failed = transfer.state { true } else { false } }

    private var symbol: String {
        switch (transfer.state, transfer.direction) {
        case (.failed, _): "exclamationmark.triangle"
        case (_, .toMachine): "arrow.up.circle"
        case (_, .fromMachine): "arrow.down.circle"
        }
    }

    private func remove(_ title: LocalizedStringKey) -> some View {
        Button {
            transfers.remove(transfer.id)
        } label: {
            icon(title, "xmark.circle")
        }
    }

    private func icon(_ title: LocalizedStringKey, _ symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .labelStyle(.iconOnly)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
    }
}

// Something dragged here or picked from the photo library. The system's copy goes when this returns.
struct ReceivedFile: Transferable {
    var url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .data) { received in
            let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appending(path: received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return ReceivedFile(url: copy)
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let file: URL
    // Whether an app took it.
    let done: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, isCompleted, _, _ in done(isCompleted) }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
