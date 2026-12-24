import AVFoundation
import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI
import VisionKit

struct ScanCodeView: View {
    enum Camera { case asking, ready, off, missing }

    let model: AddMacModel
    @State private var camera = Camera.asking
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch camera {
            case .asking: Color.clear
            case .ready:
                CodeScanner { model.scanned($0) }
                    .ignoresSafeArea()
                    .accessibilityLabel("Camera")
                    .accessibilityHint("Point it at the code on your Mac.")
                    .safeAreaInset(edge: .bottom) { hint }
            case .off: CameraOffView(model: model)
            case .missing: CameraMissingView(model: model)
            }
        }
        .navigationTitle("Scan Code")
        .onChange(of: model.scanFailure) { _, failure in
            guard let failure else { return }
            AccessibilityNotification.Announcement(failure.scannerText).post()
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            camera = await Self.state()
        }
    }

    private var hint: some View {
        Text(verbatim: model.scanFailure?.scannerText ?? String(localized: "Point the camera at the code on your Mac."))
            .multilineTextAlignment(.center)
            .padding()
            .glassEffect()
            .padding()
    }

    static func state() async -> Camera {
        #if DEBUG
            if let camera = StagedScene.current?.camera { return camera }
        #endif
        guard DataScannerViewController.isSupported else { return .missing }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined: guard await AVCaptureDevice.requestAccess(for: .video) else { return .off }
        case .denied: return .off
        case .authorized, .restricted: break
        @unknown default: break
        }
        // Screen Time can turn the camera off for every app.
        return DataScannerViewController.isAvailable ? .ready : .missing
    }
}

@MainActor extension PairingFailure {
    fileprivate var scannerText: String {
        if case .mac(.appTooOld) = self {
            return String(localized: "Update OSMates on this \(Device.name) to use this code.")
        }
        return String(localized: "This isn’t an OSMates code. Scan the one on your Mac.")
    }
}

private struct CameraOffView: View {
    let model: AddMacModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        ContentUnavailableView {
            Label("Camera Is Off", systemImage: "camera")
        } description: {
            Text("OSMates needs the camera to scan the code on your Mac.")
        } actions: {
            Group {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.borderedProminent)
                Button("Enter Address Instead") { model.entries = [.address] }
            }
            .pageActions()
        }
    }
}

private struct CameraMissingView: View {
    let model: AddMacModel

    var body: some View {
        ContentUnavailableView {
            Label("Can’t Scan on This \(Device.name)", systemImage: "camera")
        } description: {
            Text("Enter the address that your Mac shows instead.")
        } actions: {
            Group {
                Button("Enter Address Instead") { model.entries = [.address] }.buttonStyle(.borderedProminent)
            }
            .pageActions()
        }
    }
}

private struct CodeScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
            recognizesMultipleItems: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.found = found
        if !scanner.isScanning { try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    final class Coordinator: DataScannerViewControllerDelegate {
        var found: (String) -> Void

        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(
            _ scanner: DataScannerViewController, didAdd added: [RecognizedItem], allItems: [RecognizedItem]
        ) {
            for case .barcode(let code) in added {
                if let text = code.payloadStringValue { found(text) }
            }
        }
    }
}
