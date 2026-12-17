import CoreImage
import CoreImage.CIFilterBuiltins
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Settings > Remote > Add a Passkey…: the link as a QR code to scan with the phone, and as text to copy (ADR-0174).
struct PasskeySheet: View {
    @Environment(RemoteSettingsModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            PageTitle(
                title: String(localized: "Add a Passkey", bundle: .module),
                lead: String(
                    localized: "Scan the code with the phone’s camera, or open the link on the computer.",
                    bundle: .module),
                font: .title2)
            if let invite = model.invite {
                if let code = Self.code(invite.link) {
                    Image(decorative: code, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .aspectRatio(1, contentMode: .fit)
                        .frame(maxWidth: 200, maxHeight: 200)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(Text("QR code of the link", bundle: .module))
                }
                Form {
                    CopyableRow(label: Text("Link", bundle: .module), text: invite.link, identifier: "passkey.link")
                }
                .dialogForm()
                FormDetail(
                    String(
                        localized:
                            "Then name the passkey and confirm with Face ID, Touch ID or the device’s code. The link works once, until \(invite.expiresAt.formatted(date: .omitted, time: .shortened)), on a device in your tailnet.",
                        bundle: .module))
            }
        } buttons: {
            Button {
                dismiss()
            } label: {
                Text("Done", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("passkey.done")
        }
        .onExitCommand { dismiss() }
    }

    // Core Image's own generator, at medium error correction.
    static func code(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}
