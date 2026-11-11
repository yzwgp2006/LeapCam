@preconcurrency import AVFoundation
import Foundation

struct RecordingSegment: Identifiable, Codable, Equatable {
    let id: UUID
    let url: URL
    let startedAt: Date
    let endedAt: Date

    var duration: TimeInterval {
        endedAt.timeIntervalSince(startedAt)
    }
}

/// writer 在滚动录制队列创建，结束时一次性转移给单个异步任务。
final class SegmentWriter: @unchecked Sendable {
    enum WriterError: LocalizedError {
        case writerNotStarted
        case cannotCreateWriter
        case cannotCreateInput
        case failedToFinish

        var errorDescription: String? {
            switch self {
            case .writerNotStarted:
                return "片段写入器尚未启动。"
            case .cannotCreateWriter:
                return "无法创建片段写入器。"
            case .cannotCreateInput:
                return "无法创建音视频写入通道。"
            case .failedToFinish:
                return "片段写入完成失败。"
            }
        }
    }

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var outputURL: URL?
    private var startedAt: Date?
    private var segmentID: UUID?
    private var pendingVideoBuffers: [CMSampleBuffer] = []
    private var pendingAudioBuffers: [CMSampleBuffer] = []
    private var firstVideoTime: CMTime?
    private var lastVideoEndTime: CMTime?
    private var sessionStarted = false
    private let frameRate: Int

    init(frameRate: Int = 30) {
        self.frameRate = frameRate
    }

    func start(outputURL: URL, startedAt: Date = Date()) throws {
        reset()

        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: nil
        )

        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }

        do {
            assetWriter = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
            self.outputURL = outputURL
            self.startedAt = startedAt
            segmentID = UUID()
        } catch {
            throw WriterError.cannotCreateWriter
        }
    }

    func append(_ sampleBuffer: CMSampleBuffer, mediaType: AVMediaType) throws {
        guard let assetWriter else { throw WriterError.writerNotStarted }
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }
        guard assetWriter.status == .unknown || assetWriter.status == .writing else {
            throw assetWriter.error ?? WriterError.cannotCreateWriter
        }

        if mediaType == .video, videoInput == nil {
            videoInput = try makeVideoInput(from: sampleBuffer, writer: assetWriter)
        } else if mediaType == .audio, audioInput == nil {
            audioInput = try makeAudioInput(from: sampleBuffer, writer: assetWriter)
        }

        if !sessionStarted {
            cachePendingBuffer(sampleBuffer, mediaType: mediaType)
            guard videoInput != nil, audioInput != nil,
                  let firstVideoBuffer = pendingVideoBuffers.first else { return }
            let startTime = CMSampleBufferGetPresentationTimeStamp(firstVideoBuffer)
            guard assetWriter.startWriting() else {
                throw assetWriter.error ?? WriterError.cannotCreateWriter
            }
            assetWriter.startSession(atSourceTime: startTime)
            sessionStarted = true
            firstVideoTime = startTime
            try flushPendingBuffers(startTime: startTime)
            return
        }

        try appendReadyBuffer(sampleBuffer, mediaType: mediaType)
    }

    /// 返回当前片段已经接收的视频媒体时长。
    var currentMediaDuration: TimeInterval {
        guard let firstVideoTime, let lastVideoEndTime else { return 0 }
        let duration = (lastVideoEndTime - firstVideoTime).seconds
        return duration.isFinite ? max(0, duration) : 0
    }

    /// 判断当前视频帧是否应作为下一片段的首帧。
    func shouldRotate(before sampleBuffer: CMSampleBuffer, segmentDuration: TimeInterval) -> Bool {
        guard sessionStarted, let firstVideoTime else { return false }
        let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let elapsed = (presentationTime - firstVideoTime).seconds
        return elapsed.isFinite && elapsed >= segmentDuration
    }

    private func cachePendingBuffer(_ sampleBuffer: CMSampleBuffer, mediaType: AVMediaType) {
        switch mediaType {
        case .video:
            pendingVideoBuffers.append(sampleBuffer)
        case .audio:
            pendingAudioBuffers.append(sampleBuffer)
        default:
            break
        }
        if pendingAudioBuffers.count > 120 {
            pendingAudioBuffers.removeFirst(pendingAudioBuffers.count - 120)
        }
    }

    private func flushPendingBuffers(startTime: CMTime) throws {
        for buffer in pendingVideoBuffers
            where CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(buffer), startTime) >= 0 {
            try appendReadyBuffer(buffer, mediaType: .video)
        }
        for buffer in pendingAudioBuffers
            where CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(buffer), startTime) >= 0 {
            try appendReadyBuffer(buffer, mediaType: .audio)
        }
        pendingVideoBuffers.removeAll(keepingCapacity: true)
        pendingAudioBuffers.removeAll(keepingCapacity: true)
    }

    private func appendReadyBuffer(_ sampleBuffer: CMSampleBuffer, mediaType: AVMediaType) throws {
        let input: AVAssetWriterInput?
        switch mediaType {
        case .video:
            input = videoInput
        case .audio:
            input = audioInput
        default:
            return
        }
        guard let input, input.isReadyForMoreMediaData else { return }
        guard input.append(sampleBuffer) else {
            throw assetWriter?.error ?? WriterError.cannotCreateWriter
        }
        if mediaType == .video {
            let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let sampleDuration = CMSampleBufferGetDuration(sampleBuffer)
            let endTime = sampleDuration.isNumeric && CMTimeCompare(sampleDuration, .zero) > 0
                ? presentationTime + sampleDuration
                : presentationTime
            if firstVideoTime == nil { firstVideoTime = presentationTime }
            if lastVideoEndTime == nil || CMTimeCompare(endTime, lastVideoEndTime!) > 0 {
                lastVideoEndTime = endTime
            }
        }
    }

    func finish(endedAt: Date = Date()) async throws -> RecordingSegment {
        guard let assetWriter, let outputURL, let startedAt, let segmentID else {
            throw WriterError.writerNotStarted
        }
        guard sessionStarted else {
            cancel()
            throw WriterError.failedToFinish
        }

        videoInput?.markAsFinished()
        audioInput?.markAsFinished()

        let mediaDuration = currentMediaDuration
        let mediaEndedAt = mediaDuration > 0
            ? startedAt.addingTimeInterval(mediaDuration)
            : endedAt
        await assetWriter.finishWriting()
        guard assetWriter.status == .completed else {
            let error = assetWriter.error ?? WriterError.failedToFinish
            reset()
            throw error
        }
        let segment = RecordingSegment(
            id: segmentID,
            url: outputURL,
            startedAt: startedAt,
            endedAt: max(mediaEndedAt, startedAt)
        )
        reset()
        return segment
    }

    /// 返回当前写入器的稳定分段标识，供结束写入前预登记恢复清单。
    func segmentDescriptor(endedAt: Date) -> RecordingSegment? {
        guard let segmentID, let outputURL, let startedAt else { return nil }
        let mediaEndedAt = currentMediaDuration > 0
            ? startedAt.addingTimeInterval(currentMediaDuration)
            : endedAt
        return RecordingSegment(
            id: segmentID,
            url: outputURL,
            startedAt: startedAt,
            endedAt: max(mediaEndedAt, startedAt)
        )
    }

    func cancel() {
        assetWriter?.cancelWriting()
        if let outputURL, FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }
        reset()
    }

    private func makeVideoInput(from sampleBuffer: CMSampleBuffer, writer: AVAssetWriter) throws -> AVAssetWriterInput {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) else {
            throw WriterError.cannotCreateInput
        }

        let dimensions = CMVideoFormatDescriptionGetDimensions(formatDescription)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(dimensions.width),
            AVVideoHeightKey: Int(dimensions.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoExpectedSourceFrameRateKey: frameRate,
                AVVideoMaxKeyFrameIntervalKey: frameRate * 2,
                AVVideoAllowFrameReorderingKey: false
            ]
        ]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true

        guard writer.canAdd(input) else { throw WriterError.cannotCreateInput }
        writer.add(input)
        return input
    }

    private func makeAudioInput(from sampleBuffer: CMSampleBuffer, writer: AVAssetWriter) throws -> AVAssetWriterInput {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 44_100,
            AVEncoderBitRateKey: 64_000
        ]

        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        input.expectsMediaDataInRealTime = true

        guard writer.canAdd(input) else { throw WriterError.cannotCreateInput }
        writer.add(input)
        return input
    }

    private func reset() {
        assetWriter = nil
        videoInput = nil
        audioInput = nil
        outputURL = nil
        startedAt = nil
        segmentID = nil
        pendingVideoBuffers.removeAll(keepingCapacity: true)
        pendingAudioBuffers.removeAll(keepingCapacity: true)
        firstVideoTime = nil
        lastVideoEndTime = nil
        sessionStarted = false
    }
}
