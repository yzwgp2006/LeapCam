import AVFoundation
import Foundation
import UIKit

enum CameraOrientation: String, Codable, Equatable {
    case portrait
    case landscapeLeft
    case landscapeRight

    /// 将设备物理方向转换为相机方向，忽略平放、朝下和未知等不稳定姿态。
    init?(deviceOrientation: UIDeviceOrientation) {
        switch deviceOrientation {
        case .portrait:
            self = .portrait
        case .landscapeLeft:
            self = .landscapeLeft
        case .landscapeRight:
            self = .landscapeRight
        default:
            return nil
        }
    }
}

enum CameraLensMode: String, CaseIterable {
    case wide
    case ultraWide

    var title: String {
        switch self {
        case .wide:
            return "普通"
        case .ultraWide:
            return "超广角"
        }
    }

    var systemImageName: String {
        switch self {
        case .wide:
            return "camera"
        case .ultraWide:
            return "camera.aperture"
        }
    }
}

enum CameraVideoQuality: String, CaseIterable, Identifiable {
    case hd720
    case hd1080
    case uhd4K

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hd720:
            return "720p"
        case .hd1080:
            return "1080p"
        case .uhd4K:
            return "4K"
        }
    }

    var resolution: String {
        title
    }

    var preset: AVCaptureSession.Preset {
        switch self {
        case .hd720:
            return .hd1280x720
        case .hd1080:
            return .hd1920x1080
        case .uhd4K:
            return .hd4K3840x2160
        }
    }

    /// 判断设备格式尺寸是否对应当前清晰度。
    func matches(width: Int, height: Int) -> Bool {
        let longEdge = max(width, height)
        let shortEdge = min(width, height)
        switch self {
        case .hd720:
            return longEdge == 1280 && shortEdge == 720
        case .hd1080:
            return longEdge == 1920 && shortEdge == 1080
        case .uhd4K:
            return longEdge == 3840 && shortEdge == 2160
        }
    }
}

struct CameraConfiguration {
    var position: AVCaptureDevice.Position = .back
    var videoQuality: CameraVideoQuality = .hd1080
    var frameRate: Int32 = 30
    var isStabilizationEnabled = true
    var lensMode: CameraLensMode = .wide
}
