import AVFoundation
import Photos
import Speech

enum PermissionError: LocalizedError {
    case cameraDenied
    case microphoneDenied
    case speechDenied
    case photoLibraryDenied

    var errorDescription: String? {
        switch self {
        case .cameraDenied:
            return "相机权限未开启。"
        case .microphoneDenied:
            return "麦克风权限未开启。"
        case .speechDenied:
            return "语音识别权限未开启。"
        case .photoLibraryDenied:
            return "相册写入权限未开启。"
        }
    }
}

/// 权限协调器无共享可变状态。
final class PermissionCoordinator: Sendable {
    func requestCameraAndMicrophone() async throws {
        let cameraGranted = await requestCamera()
        guard cameraGranted else { throw PermissionError.cameraDenied }

        let microphoneGranted = await requestMicrophone()
        guard microphoneGranted else { throw PermissionError.microphoneDenied }
    }

    func requestCamera() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    func requestMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    func requestSpeechRecognition() async throws {
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }

        guard status == .authorized else {
            throw PermissionError.speechDenied
        }
    }

    func requestPhotoLibraryAddOnly() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw PermissionError.photoLibraryDenied
        }
    }
}
