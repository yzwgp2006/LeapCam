import AVFoundation
import SwiftUI

/// 原生二维码扫描页面，用于扫描 LeapCam Studio 电脑端配对二维码并自动建立信任连接。
struct QRCodeScannerView: View {
    let onScanned: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var scannerError: String?

    var body: some View {
        ZStack {
            Color(red: 0.03, green: 0.05, blue: 0.07).ignoresSafeArea()

            if let scannerError {
                VStack(spacing: 14) {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 44))
                        .foregroundStyle(Color(red: 0.31, green: 0.88, blue: 0.78))
                    Text("无法启动扫码相机")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(scannerError)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    Button("关闭") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(red: 0.31, green: 0.88, blue: 0.78))
                }
            } else {
                CameraQRPreview(
                    onCode: { code in
                        onScanned(code)
                        dismiss()
                    },
                    onFailure: { message in
                        scannerError = message
                    }
                )
                .ignoresSafeArea()

                // 静速半透明取景框遮罩
                VStack {
                    HStack {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .background(.black.opacity(0.55), in: Circle())
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 16)

                    Spacer()

                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Color(red: 0.31, green: 0.88, blue: 0.78), lineWidth: 2.5)
                        .frame(width: 248, height: 248)
                        .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 22, style: .continuous))

                    Text("将电脑端「手机接收」二维码置于框内")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(.black.opacity(0.62), in: Capsule())
                        .padding(.top, 22)

                    Text("扫码后将自动信任该电脑并立即开始传输")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.74))
                        .padding(.top, 6)

                    Spacer()
                }
            }
        }
    }
}

private struct CameraQRPreview: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    let onFailure: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.onCode = onCode
        controller.onFailure = onFailure
        return controller
    }

    func updateUIViewController(_ uiViewController: ScannerController, context: Context) {}

    final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onCode: ((String) -> Void)?
        var onFailure: ((String) -> Void)?

        private let session = AVCaptureSession()
        private let sessionQueue = DispatchQueue(label: "com.sportcamera.qr-scanner")
        private var previewLayer: AVCaptureVideoPreviewLayer?
        private var didEmit = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            configureSession()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            previewLayer?.frame = view.bounds
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            sessionQueue.async { [session] in
                if session.isRunning { session.stopRunning() }
            }
        }

        private func configureSession() {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                startCapture()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                    DispatchQueue.main.async {
                        if granted {
                            self?.startCapture()
                        } else {
                            self?.onFailure?("未开启相机权限，请在系统设置中允许访问相机。")
                        }
                    }
                }
            default:
                onFailure?("未开启相机权限，请在系统设置中允许访问相机。")
            }
        }

        private func startCapture() {
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device) else {
                onFailure?("当前设备没有可用的后置摄像头。")
                return
            }
            let output = AVCaptureMetadataOutput()
            guard session.canAddInput(input), session.canAddOutput(output) else {
                onFailure?("无法初始化扫码会话。")
                return
            }
            session.addInput(input)
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            guard output.availableMetadataObjectTypes.contains(.qr) else {
                onFailure?("当前相机不支持二维码识别。")
                return
            }
            output.metadataObjectTypes = [.qr]

            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            previewLayer = layer

            sessionQueue.async { [session] in
                session.startRunning()
            }
        }

        func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            guard !didEmit,
                  let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = obj.stringValue,
                  !value.isEmpty else { return }
            didEmit = true
            let feedback = UINotificationFeedbackGenerator()
            feedback.notificationOccurred(.success)
            sessionQueue.async { [session] in
                if session.isRunning { session.stopRunning() }
            }
            onCode?(value)
        }
    }
}
