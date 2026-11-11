import AVFoundation
import Foundation
import UIKit

/// 缩略图生成器无共享可变状态。
final class ThumbnailGenerator: Sendable {
    /// 在后台验证缩略图文件存在且能实际解码出像素内容。
    func isValidThumbnail(at url: URL) async -> Bool {
        await Task.detached(priority: .utility) {
            guard FileManager.default.fileExists(atPath: url.path),
                  let image = UIImage(contentsOfFile: url.path) else { return false }
            return image.cgImage != nil || image.ciImage != nil
        }.value
    }

    /// 提取应用视频方向后的画面并原子写入 JPEG 缩略图。
    func generateThumbnail(for videoURL: URL, outputURL: URL) async throws -> URL {
        let asset = AVURLAsset(url: videoURL)
        let duration = try await asset.load(.duration).seconds
        let requestedTime = CMTime(
            seconds: min(max(duration * 0.1, 0), 1),
            preferredTimescale: 600
        )
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 320)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)

        let image = try await withCheckedThrowingContinuation { continuation in
            generator.generateCGImageAsynchronously(for: requestedTime) { image, _, error in
                if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: error ?? CocoaError(.fileReadCorruptFile))
                }
            }
        }
        try await Task.detached(priority: .utility) {
            guard let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.82) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try data.write(to: outputURL, options: .atomic)
        }.value
        return outputURL
    }
}
