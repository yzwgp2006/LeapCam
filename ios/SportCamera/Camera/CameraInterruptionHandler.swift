import AVFoundation
import Foundation

final class CameraInterruptionHandler: NSObject {
    var onInterrupted: ((String) -> Void)?
    var onInterruptionEnded: (() -> Void)?
    var onRuntimeError: ((Error?) -> Void)?

    func register(session: AVCaptureSession) {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sessionWasInterrupted),
            name: .AVCaptureSessionWasInterrupted,
            object: session
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sessionInterruptionEnded),
            name: .AVCaptureSessionInterruptionEnded,
            object: session
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sessionRuntimeError),
            name: .AVCaptureSessionRuntimeError,
            object: session
        )
    }

    @objc private func sessionWasInterrupted(_ notification: Notification) {
        onInterrupted?("相机会话被系统中断。")
    }

    @objc private func sessionInterruptionEnded(_ notification: Notification) {
        onInterruptionEnded?()
    }

    @objc private func sessionRuntimeError(_ notification: Notification) {
        let error = notification.userInfo?[AVCaptureSessionErrorKey] as? Error
        onRuntimeError?(error)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}
