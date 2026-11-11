import AVFoundation

struct CameraCapabilityProvider {
    private let candidateFrameRates = [24, 30, 50, 60]

    func supportsBackWideCamera() -> Bool {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil
    }

    /// 枚举指定镜头在当前清晰度下真实支持的常用帧率。
    func supportedFrameRates(
        for quality: CameraVideoQuality,
        lensMode: CameraLensMode = .wide
    ) -> [Int] {
        guard let device = cameraDevice(for: lensMode) else { return [] }
        return candidateFrameRates.filter { frameRate in
            bestFormat(for: device, quality: quality, frameRate: frameRate) != nil
        }
    }

    /// 返回指定的后置物理镜头，不静默替换为其他焦段。
    func cameraDevice(for lensMode: CameraLensMode) -> AVCaptureDevice? {
        let deviceType: AVCaptureDevice.DeviceType = switch lensMode {
        case .wide: .builtInWideAngleCamera
        case .ultraWide: .builtInUltraWideCamera
        }
        return AVCaptureDevice.default(deviceType, for: .video, position: .back)
    }

    /// 为清晰度和帧率选择支持标准防抖、非 HDR 优先的设备格式。
    func bestFormat(
        for device: AVCaptureDevice,
        quality: CameraVideoQuality,
        frameRate: Int
    ) -> AVCaptureDevice.Format? {
        let matchingFormats = device.formats.filter { format in
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard quality.matches(width: Int(dimensions.width), height: Int(dimensions.height)) else { return false }
            return format.videoSupportedFrameRateRanges.contains { range in
                Double(frameRate) >= range.minFrameRate && Double(frameRate) <= range.maxFrameRate
            }
        }

        return matchingFormats.max { lhs, rhs in
            formatScore(lhs) < formatScore(rhs)
        }
    }

    private func formatScore(_ format: AVCaptureDevice.Format) -> Int {
        var score = 0
        if format.isVideoStabilizationModeSupported(.standard) { score += 2 }
        if !format.isVideoHDRSupported { score += 1 }
        return score
    }
}
