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
    @Environment(\.scenePhase) private var phase
    @State private var pendingReplacement: ParsedBLECredentials?
    @State private var scannerGeneration = 0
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
        .obsidianSheetChrome()
        .onChange(of: phase) { _, value in
            // Camera permission can change while the rider is in iOS Settings.
            if value == .active {
                cameraAuthorized = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
            }
        }
        .alert("Replace saved pairing?", isPresented: Binding(
            get: { pendingReplacement != nil },
            set: { if !$0 { pendingReplacement = nil } }
        ), presenting: pendingReplacement) { parsed in
            Button("Replace", role: .destructive) { save(parsed) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This phone already has a scooter paired. The new pairing replaces it.")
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
            if cameraAuthorized && scannerActive && AVCaptureDevice.default(for: .video) != nil {
                QRScannerRepresentable { code in
                    scannerActive = false
                    importPayload(code)
                }
                .id(scannerGeneration)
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
                    Text(scannerMessage)
                        .font(F.pill)
                        .foregroundStyle(P.textSecondary)
                    Spacer()
                    if cameraAuthorized && AVCaptureDevice.default(for: .video) != nil {
                        Button {
                            scannerGeneration += 1
                            scannerActive = true
                            statusMessage = nil
                        } label: {
                            Text("Rescan").gloveTapTarget()
                        }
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
                .privacySensitive()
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
            .buttonStyle(.cockpitPress)
            .disabled(rawPayload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .cockpitCard()
    }

    private var scannerMessage: String {
        if AVCaptureDevice.default(for: .video) == nil { return "No camera. Paste your link below." }
        if !cameraAuthorized { return "Camera access is off. Allow it in Settings or paste your link below." }
        return isError ? "That code isn’t a pairing code." : "QR captured"
    }

    private func importPayload(_ payload: String) {
        do {
            let parsed = try KeychainCredentialStore.parseQRPayload(payload)
            isError = false
            if (try? store.loadBLEPairing()) != nil {
                pendingReplacement = parsed
            } else {
                save(parsed)
            }
        } catch {
            isError = true
            statusMessage = "This code doesn’t contain a serial and pairing password. A serial sticker alone won’t work."
        }
    }

    private func save(_ parsed: ParsedBLECredentials) {
        do {
            try store.saveBLECredentials(parsed)
            isError = false
            rawPayload = ""
            statusMessage = "Pairing saved to Keychain."
            // Leave the confirmation on screen long enough to read before the sheet closes.
            Task {
                try? await Task.sleep(for: .milliseconds(900))
                onImported?(parsed)
            }
        } catch {
            isError = true
            statusMessage = "Couldn’t save to Keychain. Unlock your phone and try again."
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
