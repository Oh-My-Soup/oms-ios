import AVFoundation
import SwiftUI
import UIKit
import VisionKit

/// Result of one scan (port of QrScanner.Outcome).
enum QrScanOutcome: Equatable {
    case scanned(String)
    case cancelled
    case error(String)
}

/**
 * Full-screen QR scanner: VisionKit's `DataScannerViewController` when the device supports it,
 * else an AVFoundation `AVCaptureMetadataOutput` preview. Unlike Android's Play-services scanner,
 * iOS needs the camera permission; when it is denied the cover explains how to allow it.
 * `onOutcome` runs once on the main actor.
 */
struct QrScannerView: View {
    let onOutcome: (QrScanOutcome) -> Void

    private enum CameraAccess { case checking, granted, denied }

    @State private var access: CameraAccess = .checking
    /// An outcome was reported (only the first counts).
    @State private var reported = false
    /// Drives the success haptic.
    @State private var scanned = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch access {
            case .checking:
                ProgressView().tint(.white)
            case .granted:
                scanner.ignoresSafeArea()
            case .denied:
                deniedMessage
            }
        }
        .overlay(alignment: .topTrailing) {
            Button {
                deliver(.cancelled)
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Cancel")
            .padding(16)
        }
        .overlay(alignment: .bottom) {
            if access == .granted {
                Label(AppStrings.scanHint, systemImage: "qrcode.viewfinder")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
            }
        }
        .environment(\.colorScheme, .dark)
        .sensoryFeedback(.success, trigger: scanned)
        .task { await checkAccess() }
    }

    @ViewBuilder private var scanner: some View {
        if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
            DataScannerView { deliverCode($0) }
        } else {
            CaptureScannerView(
                onCode: { deliverCode($0) },
                onFailure: { deliver(.error(AppStrings.errorScanFailed($0))) }
            )
        }
    }

    private var deniedMessage: some View {
        VStack(spacing: 16) {
            ContentUnavailableView {
                Label(AppStrings.cameraDeniedTitle, systemImage: "camera.fill")
            } description: {
                Text(AppStrings.cameraDeniedBody)
            } actions: {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.glassProminent)
            }
        }
        .foregroundStyle(.white)
    }

    private func checkAccess() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            access = .granted
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            access = granted ? .granted : .denied
        default:
            access = .denied
        }
    }

    private func deliverCode(_ text: String) {
        if text.isWhitespaceOnly {
            deliver(.error(AppStrings.errorQrEmpty))
        } else {
            deliver(.scanned(text))
        }
    }

    private func deliver(_ outcome: QrScanOutcome) {
        guard !reported else { return }
        reported = true
        if case .scanned = outcome { scanned = true }
        onOutcome(outcome)
    }
}

// MARK: - VisionKit

private struct DataScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: true,
            isHighlightingEnabled: true
        )
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        context.coordinator.onCode = onCode
        if !controller.isScanning { try? controller.startScanning() }
    }

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onCode: (String) -> Void
        private var done = false

        init(onCode: @escaping (String) -> Void) {
            self.onCode = onCode
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in addedItems {
                if case .barcode(let barcode) = item {
                    done = true
                    onCode(barcode.payloadStringValue ?? "")
                    return
                }
            }
        }
    }
}

// MARK: - AVFoundation fallback

private struct CaptureScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    let onFailure: (String) -> Void

    func makeUIViewController(context: Context) -> CaptureScannerController {
        CaptureScannerController(onCode: onCode, onFailure: onFailure)
    }

    func updateUIViewController(_ controller: CaptureScannerController, context: Context) {}
}

private final class CaptureScannerController: UIViewController {
    private let captureSession = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let metadataDelegate: MetadataDelegate
    private let onFailure: (String) -> Void
    private var configured = false

    init(onCode: @escaping (String) -> Void, onFailure: @escaping (String) -> Void) {
        self.metadataDelegate = MetadataDelegate(onCode: onCode)
        self.onFailure = onFailure
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              captureSession.canAddInput(input) else {
            fail(AppStrings.noCamera)
            return
        }
        captureSession.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard captureSession.canAddOutput(output) else {
            fail(AppStrings.noCamera)
            return
        }
        captureSession.addOutput(output)
        output.setMetadataObjectsDelegate(metadataDelegate, queue: .main)
        if output.availableMetadataObjectTypes.contains(.qr) {
            output.metadataObjectTypes = [.qr]
        }
        let layer = AVCaptureVideoPreviewLayer(session: captureSession)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        previewLayer = layer
        configured = true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard configured else { return }
        let session = captureSession
        // startRunning blocks; keep it off the main thread.
        DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let session = captureSession
        DispatchQueue.global(qos: .userInitiated).async { session.stopRunning() }
    }

    private func fail(_ reason: String) {
        // Not during SwiftUI's view update.
        DispatchQueue.main.async { [onFailure] in onFailure(reason) }
    }
}

private final class MetadataDelegate: NSObject, AVCaptureMetadataOutputObjectsDelegate {
    private let onCode: (String) -> Void
    private var done = false

    init(onCode: @escaping (String) -> Void) {
        self.onCode = onCode
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !done else { return }
        let code = metadataObjects
            .compactMap { $0 as? AVMetadataMachineReadableCodeObject }
            .first { $0.type == .qr }
        guard let code else { return }
        done = true
        // Delivered on the main queue (see setMetadataObjectsDelegate).
        let text = code.stringValue ?? ""
        let onCode = self.onCode
        MainActor.assumeIsolated { onCode(text) }
    }
}
