// Camera QR scanning: iPhone and iPad only (Vision Pro apps get no camera; Macs use the pairing link).
#if os(iOS)
import SwiftUI
import VisionKit

/// Live camera QR scanner (VisionKit).
///
/// Every QR code it sees gets a response: a pairing link is handed to
/// `onCode`; anything else (such as Home Assistant's placeholder image shown
/// before "New pairing code" is pressed) shows a hint instead of being ignored.
struct QRScannerSheet: View {
    let onCode: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    Scanner(onCode: onCode) { message = $0 }
                        .ignoresSafeArea()
                } else {
                    ContentUnavailableView(
                        "Camera unavailable",
                        systemImage: "camera.fill",
                        description: Text("Allow camera access for Callback in Settings, or scan the code with the Camera app.")
                    )
                }
                Text(message ?? "Point the camera at the Pairing QR code in Home Assistant.")
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .padding()
                    .animation(.default, value: message)
            }
            .navigationTitle("Scan pairing code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private struct Scanner: UIViewControllerRepresentable {
        let onCode: (String) -> Void
        let onMessage: (String) -> Void

        func makeUIViewController(context: Context) -> DataScannerViewController {
            let vc = DataScannerViewController(
                recognizedDataTypes: [.barcode(symbologies: [.qr])],
                qualityLevel: .balanced,
                isHighlightingEnabled: true
            )
            vc.delegate = context.coordinator
            return vc
        }

        func updateUIViewController(_ vc: DataScannerViewController, context: Context) {
            // Start once the scanner's view is on screen; starting it earlier
            // can fail.
            guard !context.coordinator.started else { return }
            context.coordinator.started = true
            DispatchQueue.main.async {
                do {
                    try vc.startScanning()
                } catch {
                    onMessage("The camera couldn't start (\(error.localizedDescription)). Allow camera access for Callback in Settings, or scan the code with the Camera app.")
                }
            }
        }

        static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) {
            vc.stopScanning()
        }

        func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode, onMessage: onMessage) }

        final class Coordinator: NSObject, DataScannerViewControllerDelegate {
            let onCode: (String) -> Void
            let onMessage: (String) -> Void
            var started = false
            private var done = false

            init(onCode: @escaping (String) -> Void, onMessage: @escaping (String) -> Void) {
                self.onCode = onCode
                self.onMessage = onMessage
            }

            func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
                             allItems: [RecognizedItem]) {
                for item in items {
                    guard !done, case let .barcode(code) = item, let text = code.payloadStringValue else { continue }
                    if text.hasPrefix("hacallback://") {
                        done = true
                        scanner.stopScanning()
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        onCode(text)
                    } else {
                        UINotificationFeedbackGenerator().notificationOccurred(.warning)
                        onMessage(AppState.notAPairingCode)
                    }
                }
            }

            func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
                onMessage("The camera stopped: \(error.localizedDescription)")
            }
        }
    }
}

#Preview {
    QRScannerSheet { _ in }
}
#endif
