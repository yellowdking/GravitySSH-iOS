import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

enum SyncQRKind {
    case relay
    case pair

    func validate(_ raw: String) -> Result<String, SyncQRValidationError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.invalid("二维码内容为空"))
        }
        let lower = trimmed.lowercased()
        switch self {
        case .relay:
            guard lower.hasPrefix("synctool://relay") else {
                return .failure(.invalid("请扫描中继配置二维码"))
            }
            return .success(trimmed)
        case .pair:
            if lower.hasPrefix("synctool://relay") {
                return .failure(.invalid("请扫描配对或同步二维码"))
            }
            if lower.hasPrefix("synctool://pair") {
                return .success(trimmed)
            }
            let roomClean = trimmed.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")
            if roomClean.count == 8, roomClean.allSatisfy({ $0.isLetter || $0.isNumber }) {
                return .success(trimmed)
            }
            return .failure(.invalid("无法识别该同步二维码"))
        }
    }
}

enum SyncQRValidationError: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self {
        case .invalid(let msg): return msg
        }
    }
}

struct SyncQRCodeView: View {
    let payload: String
    var size: CGFloat = 216

    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private var qrImage: UIImage? {
        Self.renderQRImage(payload: payload)
    }

    var body: some View {
        Group {
            if let img = qrImage {
                Image(uiImage: img)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .padding(14)
                    .frame(width: size, height: size)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.white)
                    )
            } else {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(AgPalette.surface)
                    .frame(width: size, height: size)
            }
        }
    }

    static func correctionLevel(for payload: String) -> String {
        payload.utf8.count > 110 ? "L" : "M"
    }

    static func renderQRImage(payload: String) -> UIImage? {
        guard !payload.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = correctionLevel(for: payload)
        guard let output = filter.outputImage else { return nil }

        let falseColor = CIFilter.falseColor()
        falseColor.inputImage = output
        falseColor.color0 = CIColor(red: 11.0 / 255.0, green: 13.0 / 255.0, blue: 18.0 / 255.0)
        falseColor.color1 = CIColor.white

        let colored = falseColor.outputImage ?? output
        let scaled = colored.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

struct SyncQRScannerSheet: View {
    let expectedKind: SyncQRKind
    let title: String
    let onScanned: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var authStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var manualInput = ""
    @State private var scanError: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                #if !targetEnvironment(simulator)
                cameraContentView
                #else
                simulatorPasteFallbackView
                #endif

                if let scanError, !scanError.isEmpty {
                    AgBanner(text: scanError, color: AgPalette.red)
                        .padding(.horizontal, 16)
                }

                AgSecondaryButton(title: "从剪贴板读取", icon: "doc.on.clipboard", tint: AgPalette.cyan) {
                    guard let clip = UIPasteboard.general.string else {
                        scanError = "剪贴板为空"
                        return
                    }
                    handleCandidate(clip)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .task {
                #if !targetEnvironment(simulator)
                if authStatus == .notDetermined {
                    let granted = await AVCaptureDevice.requestAccess(for: .video)
                    authStatus = granted ? .authorized : .denied
                } else {
                    authStatus = AVCaptureDevice.authorizationStatus(for: .video)
                }
                #endif
            }
        }
    }

    #if !targetEnvironment(simulator)
    @ViewBuilder
    private var cameraContentView: some View {
        if authStatus == .authorized {
            ZStack {
                QRCameraPreviewRepresentable { raw in
                    handleCandidate(raw)
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(AgPalette.cyan, lineWidth: 2.5)
                    .frame(width: 216, height: 216)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 16)
            .padding(.top, 12)
        } else if authStatus == .denied || authStatus == .restricted {
            VStack(spacing: 14) {
                Spacer()
                Image(systemName: "camera.fill")
                    .font(.system(size: 38))
                    .foregroundColor(AgPalette.textMuted)
                Text("未授权相机权限")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(AgPalette.textPrimary)
                AgPrimaryButton(title: "打开系统设置", icon: "gear") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                }
                .frame(maxWidth: 200)
                Spacer()
            }
            .padding(24)
        } else {
            Spacer()
            ProgressView().tint(AgPalette.cyan)
            Spacer()
        }
    }
    #else
    private var simulatorPasteFallbackView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Spacer()
            AgTextField(
                label: "二维码内容",
                placeholder: expectedKind == .relay ? "synctool://relay?..." : "synctool://pair?...",
                text: $manualInput,
                isSecure: expectedKind == .relay,
                monospaced: true,
                keyboard: .asciiCapable
            )
            AgPrimaryButton(title: "确认") {
                handleCandidate(manualInput)
            }
            .disabled(manualInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Spacer()
        }
        .padding(16)
    }
    #endif

    private func handleCandidate(_ raw: String) {
        switch expectedKind.validate(raw) {
        case .success(let valid):
            scanError = nil
            AgHaptics.notify(.success)
            onScanned(valid)
        case .failure(let err):
            scanError = err.localizedDescription
        }
    }
}

#if !targetEnvironment(simulator)
private struct QRCameraPreviewRepresentable: UIViewControllerRepresentable {
    let onCodeDetected: (String) -> Void

    func makeUIViewController(context: Context) -> QRCameraViewController {
        let vc = QRCameraViewController()
        vc.onCodeDetected = onCodeDetected
        return vc
    }

    func updateUIViewController(_ uiViewController: QRCameraViewController, context: Context) {
        uiViewController.onCodeDetected = onCodeDetected
    }
}

private final class QRCameraViewController: UIViewController {
    var onCodeDetected: ((String) -> Void)? {
        didSet { engine.onCodeDetected = onCodeDetected }
    }
    private let engine = QRCameraSessionEngine()
    private var previewLayer: AVCaptureVideoPreviewLayer?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let layer = AVCaptureVideoPreviewLayer(session: engine.session)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        previewLayer = layer
        engine.configure()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        engine.start()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        engine.stop()
    }
}

private final class QRCameraSessionEngine: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    var onCodeDetected: ((String) -> Void)?

    private let sessionQueue = DispatchQueue(label: "com.yellowdking.gravityssh.qr.camera")
    private let lock = NSLock()
    private var configured = false
    private var didEmit = false

    func configure() {
        sessionQueue.async { [weak self] in
            self?.configureOnQueue()
        }
    }

    func start() {
        lock.lock()
        didEmit = false
        lock.unlock()
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.configureOnQueue()
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    private func configureOnQueue() {
        lock.lock()
        if configured {
            lock.unlock()
            return
        }
        configured = true
        lock.unlock()

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            return
        }
        session.addInput(input)

        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        if output.availableMetadataObjectTypes.contains(.qr) {
            output.metadataObjectTypes = [.qr]
        }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              obj.type == .qr,
              let value = obj.stringValue,
              !value.isEmpty else {
            return
        }
        lock.lock()
        if didEmit {
            lock.unlock()
            return
        }
        didEmit = true
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.onCodeDetected?(value)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.didEmit = false
            self.lock.unlock()
        }
    }
}
#endif
