@preconcurrency import AVFoundation
import SwiftUI

struct CredentialImportSheet: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    let store: KeychainCredentialStore
    var onImported: ((ParsedBLECredentials) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var rawPayload = ""
    @State private var statusMessage: String?
    @State private var isError = false
    @State private var cameraAuthorized = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    @State private var scannerActive = true

    init(store: KeychainCredentialStore = .shared, onImported: ((ParsedBLECredentials) -> Void)? = nil) {
        self.store = store
        self.onImported = onImported
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: S.lg) {
                    scannerCard
                    manualCard
                    if let statusMessage {
                        Text(statusMessage)
                            .font(F.detail)
                            .foregroundStyle(isError ? P.critical : P.regen)
                            .cockpitCard()
                    }
                }
                .padding(S.lg)
            }
            .scrollIndicators(.hidden)
            .background(P.canvas.ignoresSafeArea())
            .foregroundStyle(P.textPrimary)
            .navigationTitle("Pair Your Scooter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .task {
            if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                cameraAuthorized = await AVCaptureDevice.requestAccess(for: .video)
            }
        }
    }

    private var scannerCard: some View {
        VStack(alignment: .leading, spacing: S.sm) {
            Text("Scan Pairing QR Code")
                .font(F.reading)
            Text("Pair first in Segway Mobility, then close it. Scan a pairing code containing your serial and pairing password, or paste the private link below. A serial label alone won’t work.")
                .font(F.pill)
                .foregroundStyle(P.textSecondary)
            if cameraAuthorized && scannerActive {
                QRScannerRepresentable { code in
                    scannerActive = false
                    rawPayload = code
                    importPayload(code)
                }
                .frame(height: 220)
                .clipShape(RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous)
                        .strokeBorder(P.hairline, lineWidth: M.hairlineWidth)
                }
            } else {
                HStack {
                    Image(systemName: "qrcode.viewfinder")
                        .foregroundStyle(P.textSecondary)
                    Text(cameraAuthorized ? "QR captured" : "Camera unavailable. Paste your link below.")
                        .font(F.pill)
                        .foregroundStyle(P.textSecondary)
                    Spacer()
                    if cameraAuthorized {
                        Button("Rescan") { scannerActive = true }
                            .font(F.pill)
                            .foregroundStyle(P.powerDrawAccent)
                    }
                }
                .padding(S.md)
                .background(P.surface2, in: RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous))
            }
        }
        .cockpitCard()
    }

    private var manualCard: some View {
        VStack(alignment: .leading, spacing: S.sm) {
            Text("Pairing link")
                .font(F.reading)
            SecureField("Paste private pairing link", text: $rawPayload)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(F.detail.monospacedDigit())
                .padding(S.md)
                .background(P.surface2, in: RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous))
            Button {
                importPayload(rawPayload)
            } label: {
                Text(onImported == nil ? "Save to Keychain" : "Save and connect")
                    .font(F.detail)
                    .frame(maxWidth: .infinity)
                    .gloveTapTarget()
                    .foregroundStyle(P.canvas)
                    .background(P.powerDraw, in: RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(rawPayload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .cockpitCard()
    }

    private func importPayload(_ payload: String) {
        do {
            let parsed = try KeychainCredentialStore.parseQRPayload(payload)
            try store.saveBLECredentials(parsed)
            isError = false
            rawPayload = ""
            statusMessage = "Pairing saved to Keychain."
            onImported?(parsed)
        } catch {
            isError = true
            statusMessage = "Couldn’t save this pairing. Check that the code contains both the serial and password, then try again."
        }
    }
}

private struct QRScannerRepresentable: UIViewControllerRepresentable {
    let onDetect: @MainActor @Sendable (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDetect: onDetect) }

    func makeUIViewController(context: Context) -> ScannerViewController {
        let vc = ScannerViewController()
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: ScannerViewController, context: Context) {}

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        let onDetect: @MainActor @Sendable (String) -> Void
        private var delivered = false

        init(onDetect: @escaping @MainActor @Sendable (String) -> Void) { self.onDetect = onDetect }

        func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            guard !delivered,
                  let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = obj.stringValue else { return }
            delivered = true
            let callback = onDetect
            Task { @MainActor in callback(value) }
        }
    }
}

private final class ScannerViewController: UIViewController {
    weak var delegate: AVCaptureMetadataOutputObjectsDelegate?
    private let session = AVCaptureSession()
    // Configuration finishes before viewWillAppear. All start/stop operations share this queue.
    private let captureQueue = DispatchQueue(label: "com.e3cockpit.scanner")
    private var previewLayer: AVCaptureVideoPreviewLayer?

    override func viewDidLoad() {
        super.viewDidLoad()
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)

        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(delegate, queue: .main)
        guard output.availableMetadataObjectTypes.contains(.qr) else { return }
        output.metadataObjectTypes = [.qr]

        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.addSublayer(preview)
        previewLayer = preview

    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard previewLayer != nil else { return }
        captureQueue.async { [session] in
            session.startRunning()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        captureQueue.async { [session] in session.stopRunning() }
    }
}
