import AVFoundation
import Foundation

/// 合并器无共享可变状态，每次调用只使用局部 AVFoundation 对象。
final class VideoMerger: Sendable {
    enum MergeError: LocalizedError {
        case missingSegment(String)
        case invalidSegment(String)
        case exportNotCompleted
        case invalidOutput
        case missingExpectedAudio

        var errorDescription: String? {
            switch self {
            case let .missingSegment(fileName):
                return "恢复分段缺失：\(fileName)。已保留全部恢复文件。"
            case let .invalidSegment(fileName):
                return "恢复分段无法播放：\(fileName)。已保留全部恢复文件。"
            case .exportNotCompleted:
                return "视频合并未正常完成，已保留全部恢复文件。"
            case .invalidOutput:
                return "合并成片没有有效的视频轨，已保留全部恢复文件。"
            case .missingExpectedAudio:
                return "合并成片缺少预期音轨，已保留全部恢复文件。"
            }
        }
    }

    private struct CompletionMarker: Codable {
        let fileSize: Int64
        let expectsAudio: Bool
    }

    /// 合并到同目录临时文件，完整校验后再原子替换最终文件。
    func merge(segments: [RecordingSegment], outputURL: URL) async throws -> URL {
        let fileManager = FileManager.default
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: nil
        )

        let temporaryURL = outputURL.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).merge")
            .appendingPathExtension("mov")
        defer { try? fileManager.removeItem(at: temporaryURL) }

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }

        let audioTrack = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        )

        var cursor = CMTime.zero
        var preferredTransform = CGAffineTransform.identity
        var expectsAudio = false

        for segment in segments.sorted(by: { $0.startedAt < $1.startedAt }) {
            guard fileManager.fileExists(atPath: segment.url.path) else {
                throw MergeError.missingSegment(segment.url.lastPathComponent)
            }
            let asset = AVURLAsset(url: segment.url)
            guard let sourceVideoTrack = try await asset.loadTracks(withMediaType: .video).first else {
                throw MergeError.invalidSegment(segment.url.lastPathComponent)
            }

            let videoRange = try await sourceVideoTrack.load(.timeRange)
            guard videoRange.duration.isNumeric,
                  CMTimeCompare(videoRange.duration, .zero) > 0 else {
                throw MergeError.invalidSegment(segment.url.lastPathComponent)
            }
            try videoTrack.insertTimeRange(videoRange, of: sourceVideoTrack, at: cursor)
            preferredTransform = try await sourceVideoTrack.load(.preferredTransform)

            if let sourceAudioTrack = try await asset.loadTracks(withMediaType: .audio).first {
                let sourceAudioRange = try await sourceAudioTrack.load(.timeRange)
                let audioRange = CMTimeRangeGetIntersection(sourceAudioRange, otherRange: videoRange)
                if CMTimeCompare(audioRange.duration, .zero) > 0 {
                    let audioOffset = audioRange.start - videoRange.start
                    try audioTrack?.insertTimeRange(audioRange, of: sourceAudioTrack, at: cursor + audioOffset)
                    expectsAudio = true
                }
            }

            cursor = cursor + videoRange.duration
        }

        guard CMTimeCompare(cursor, .zero) > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }

        videoTrack.preferredTransform = preferredTransform

        guard let exportSession = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetPassthrough
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }

        exportSession.outputURL = temporaryURL
        exportSession.outputFileType = .mov
        exportSession.timeRange = CMTimeRange(start: .zero, duration: cursor)
        await exportSession.export()

        guard exportSession.status == .completed else {
            throw exportSession.error ?? MergeError.exportNotCompleted
        }

        try await Self.validateVideo(at: temporaryURL, expectsAudio: expectsAudio)
        let values = try temporaryURL.resourceValues(forKeys: [.fileSizeKey])
        let marker = CompletionMarker(
            fileSize: Int64(values.fileSize ?? 0),
            expectsAudio: expectsAudio
        )

        let markerURL = Self.completionMarkerURL(for: outputURL)
        try? fileManager.removeItem(at: markerURL)
        if fileManager.fileExists(atPath: outputURL.path) {
            _ = try fileManager.replaceItemAt(outputURL, withItemAt: temporaryURL)
        } else {
            try fileManager.moveItem(at: temporaryURL, to: outputURL)
        }
        let markerData = try JSONEncoder().encode(marker)
        try markerData.write(to: markerURL, options: .atomic)

        return outputURL
    }

    /// 仅接受带完成标记且当前文件属性、视频轨和预期音轨均匹配的合并成片。
    static func isCompletedOutput(at outputURL: URL) async -> Bool {
        let markerURL = completionMarkerURL(for: outputURL)
        guard FileManager.default.fileExists(atPath: outputURL.path),
              let markerData = try? Data(contentsOf: markerURL),
              let marker = try? JSONDecoder().decode(CompletionMarker.self, from: markerData),
              let values = try? outputURL.resourceValues(forKeys: [.fileSizeKey]),
              Int64(values.fileSize ?? 0) == marker.fileSize else {
            return false
        }

        do {
            try await validateVideo(at: outputURL, expectsAudio: marker.expectsAudio)
            return true
        } catch {
            return false
        }
    }

    static func completionMarkerURL(for outputURL: URL) -> URL {
        outputURL.appendingPathExtension("completed.json")
    }

    /// 验证输出至少包含正时长视频轨，并在输入含音频时验证正时长音轨。
    private static func validateVideo(at url: URL, expectsAudio: Bool) async throws {
        let asset = AVURLAsset(url: url)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw MergeError.invalidOutput
        }
        let videoRange = try await videoTrack.load(.timeRange)
        guard videoRange.duration.isNumeric,
              CMTimeCompare(videoRange.duration, .zero) > 0 else {
            throw MergeError.invalidOutput
        }
        guard expectsAudio else { return }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        for audioTrack in audioTracks {
            let audioRange = try await audioTrack.load(.timeRange)
            if audioRange.duration.isNumeric,
               CMTimeCompare(audioRange.duration, .zero) > 0 {
                return
            }
        }
        throw MergeError.missingExpectedAudio
    }
}
