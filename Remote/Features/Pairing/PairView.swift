import SwiftUI
import VisionKit

/// Pair with a Mac: scan the QR code from Hostbar › Settings › iPhone, or paste its link.
struct PairView: View {
    var onPaired: (() -> Void)? = nil
    @Environment(RemoteStore.self) private var store
    @State private var showScanner = false
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                HostbarMark(size: 92)
                    .padding(.top, 24)

                VStack(spacing: 8) {
                    Text("Control Hostbar on your Mac")
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                    Text("Switch your projects and apps on and off, change their schedules and read their logs.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(alignment: .leading, spacing: 14) {
                    Step(number: 1, text: "On your Mac, open Hostbar › Settings › iPhone.")
                    Step(number: 2, text: "Switch on \"Allow the iPhone app to connect\".")
                    Step(number: 3, text: "Scan the code that appears.")
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))

                VStack(spacing: 12) {
                    Button {
                        showScanner = true
                    } label: {
                        Label("Scan Code", systemImage: "qrcode.viewfinder")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    PasteButton(payloadType: String.self) { strings in
                        Task { @MainActor in handle(strings.first ?? "") }
                    }
                    .labelStyle(.titleAndIcon)
                    .buttonBorderShape(.capsule)
                    Text("Or copy the pairing link on your Mac (Copy Pairing Link) and paste it here.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                Label {
                    Text("Away from home? Install Tailscale on your Mac and iPhone and sign in to the same account. Hostbar finds your Mac through it automatically.")
                } icon: {
                    Image(systemName: "network.badge.shield.half.filled")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 6)
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 30)
        }
        .background(Color(.systemGroupedBackground))
        .softScrollEdges()
        .navigationTitle(store.macs.isEmpty ? "" : "Pair a Mac")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showScanner) {
            ScannerSheet { code in
                showScanner = false
                handle(code)
            }
        }
        .alert("That's not a Hostbar code", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func handle(_ text: String) {
        guard let info = PairingInfo(link: text) else {
            errorMessage = "Use the code or link from Hostbar › Settings › iPhone on your Mac."
            return
        }
        store.pair(info)
        onPaired?()
    }
}

private struct Step: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(String(number))
                .font(.subheadline.bold())
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Color.accentColor, in: Circle())
            Text(text)
        }
    }
}

/// Camera QR scanner (VisionKit). Falls back to a note when the camera isn't available.
struct ScannerSheet: View {
    let onCode: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    QRScanner(onCode: onCode)
                        .ignoresSafeArea()
                } else {
                    ContentUnavailableView(
                        "Camera not available",
                        systemImage: "camera.slash",
                        description: Text("Allow camera access in Settings, or copy the pairing link on your Mac and paste it here.")
                    )
                }
            }
            .navigationTitle("Scan Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

private struct QRScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        if !scanner.isScanning { try? scanner.startScanning() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        private var done = false

        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                guard !done, case .barcode(let code) = item, let text = code.payloadStringValue, text.hasPrefix("hostbar://") else { continue }
                done = true
                dataScanner.stopScanning()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onCode(text)
            }
        }
    }
}
