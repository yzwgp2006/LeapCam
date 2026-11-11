import AVFoundation
import AVKit
import SwiftUI
import UIKit

struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession
    let onFocus: (CGPoint, CGPoint) -> Void
    let onVolumeUp: () -> Void
    let onVolumeDown: () -> Void

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.isAccessibilityElement = true
        view.accessibilityIdentifier = "相机预览"
        view.updateSession(session)
        view.videoPreviewLayer.videoGravity = .resizeAspectFill
        view.onFocus = onFocus
        view.onVolumeUp = onVolumeUp
        view.onVolumeDown = onVolumeDown
        view.installCaptureEventInteractionIfSupported()
        view.installFocusGesture()
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.updateSession(session)
        uiView.videoPreviewLayer.videoGravity = .resizeAspectFill
        uiView.onFocus = onFocus
        uiView.onVolumeUp = onVolumeUp
        uiView.onVolumeDown = onVolumeDown
    }
}

final class PreviewView: UIView {
    var onVolumeUp: (() -> Void)?
    var onVolumeDown: (() -> Void)?
    var onFocus: ((CGPoint, CGPoint) -> Void)?

    private var storedCaptureEventInteraction: Any?
    private var isFocusGestureInstalled = false
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private var sessionStartObserver: NSObjectProtocol?

    override var safeAreaInsets: UIEdgeInsets {
        .zero
    }

    override class var layerClass: AnyClass {
        AVCaptureVideoPreviewLayer.self
    }

    deinit {
        if let sessionStartObserver {
            NotificationCenter.default.removeObserver(sessionStartObserver)
        }
    }

    var videoPreviewLayer: AVCaptureVideoPreviewLayer {
        layer as! AVCaptureVideoPreviewLayer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        videoPreviewLayer.frame = bounds
        videoPreviewLayer.videoGravity = .resizeAspectFill
        configureRotationCoordinatorIfNeeded()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        configureRotationCoordinatorIfNeeded()
    }

    /// 绑定会话并在会话启动后建立使用真实预览层的旋转协调器。
    func updateSession(_ session: AVCaptureSession) {
        if videoPreviewLayer.session !== session {
            if let sessionStartObserver {
                NotificationCenter.default.removeObserver(sessionStartObserver)
            }
            videoPreviewLayer.session = session
            sessionStartObserver = NotificationCenter.default.addObserver(
                forName: .AVCaptureSessionDidStartRunning,
                object: session,
                queue: .main
            ) { [weak self] _ in
                self?.configureRotationCoordinatorIfNeeded()
            }
        }
        configureRotationCoordinatorIfNeeded()
    }

    /// 使用系统针对当前镜头和预览层计算的角度，避免固定竖屏时手工方向映射回跳。
    private func configureRotationCoordinatorIfNeeded() {
        guard window != nil,
              let videoInput = videoPreviewLayer.session?.inputs
                .compactMap({ $0 as? AVCaptureDeviceInput })
                .first(where: { $0.device.hasMediaType(.video) }) else { return }

        if let currentDevice = rotationCoordinator?.device,
           currentDevice === videoInput.device {
            applyPreviewRotation(rotationCoordinator?.videoRotationAngleForHorizonLevelPreview ?? 0)
            return
        }

        rotationObservation = nil
        let coordinator = AVCaptureDevice.RotationCoordinator(
            device: videoInput.device,
            previewLayer: videoPreviewLayer
        )
        rotationCoordinator = coordinator
        rotationObservation = coordinator.observe(
            \.videoRotationAngleForHorizonLevelPreview,
            options: [.initial, .new]
        ) { [weak self] coordinator, _ in
            self?.applyPreviewRotation(coordinator.videoRotationAngleForHorizonLevelPreview)
        }
    }

    /// 无隐式动画地更新预览连接，避免方向变化时出现中间帧闪动。
    private func applyPreviewRotation(_ angle: CGFloat) {
        guard let connection = videoPreviewLayer.connection else { return }
        guard connection.isVideoRotationAngleSupported(angle) else { return }
        accessibilityValue = String(format: "%.0f", angle)
        guard abs(connection.videoRotationAngle - angle) > 0.01 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        connection.videoRotationAngle = angle
        CATransaction.commit()
    }

    /// 将预览点击位置转换为摄像头设备坐标并回传。
    func installFocusGesture() {
        guard !isFocusGestureInstalled else { return }
        let gesture = UITapGestureRecognizer(target: self, action: #selector(handleFocusTap(_:)))
        addGestureRecognizer(gesture)
        isFocusGestureInstalled = true
    }

    @objc private func handleFocusTap(_ gesture: UITapGestureRecognizer) {
        let viewPoint = gesture.location(in: self)
        let devicePoint = videoPreviewLayer.captureDevicePointConverted(fromLayerPoint: viewPoint)
        onFocus?(devicePoint, viewPoint)
    }

    /// 接入系统公开的相机物理按键事件：音量加开始，音量减停止。
    func installCaptureEventInteractionIfSupported() {
        guard storedCaptureEventInteraction == nil else { return }
        guard #available(iOS 17.2, *) else { return }

        let interaction = AVCaptureEventInteraction(
            primary: { [weak self] event in
                guard event.phase == .began else { return }
                self?.onVolumeDown?()
            },
            secondary: { [weak self] event in
                guard event.phase == .began else { return }
                self?.onVolumeUp?()
            }
        )
        addInteraction(interaction)
        storedCaptureEventInteraction = interaction
    }
}
