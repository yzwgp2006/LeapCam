@preconcurrency import AVFoundation
import Foundation

struct RollingBufferSnapshot: Equatable {
    static let empty = RollingBufferSnapshot(
        isRunning: false,
        committedDuration: 0,
        targetDuration: 0,
        completedBytes: 0,
        bytesPerSecond: nil
    )

    let isRunning: Bool
    let committedDuration: TimeInterval
    let targetDuration: TimeInterval
    let completedBytes: Int64
    let bytesPerSecond: Double?

    var progress: Double {
        guard targetDuration > 0 else { return 0 }
        return min(max(committedDuration / targetDuration, 0), 1)
    }

    var isReady: Bool {
        targetDuration > 0 && committedDuration >= targetDuration
    }
}

/// 录制状态、writer 和片段仓库全部由内部串行队列独占。
final class RollingBufferRecorder: @unchecked Sendable {
    /// sample buffer 在 delegate 回调后只读，并仅由滚动录制队列消费。
    private struct RetainedSampleBuffer: @unchecked Sendable {
        let value: CMSampleBuffer
    }

    private struct AudioBoundary {
        let writer: SegmentWriter
        let cutPTS: CMTime
        let endedAt: Date
        let generation: Int
        let descriptor: RecordingSegment?
    }

    private let diagnosticLogger = DiagnosticLogger.shared

    private let segmentDuration: TimeInterval
    private let outputDirectory: URL
    private let segmentStore: SegmentStore
    private var writer = SegmentWriter()
    private let queue = DispatchQueue(label: "com.sportcamera.rolling-buffer")

    private(set) var preRecordDuration: TimeInterval
    private var currentSegmentStartedAt: Date?
    private var isRunning = false
    private var shouldProtectNewSegments = false
    private var frameRate = 30
    private var generation = 0
    private var pendingFinishCount = 0
    private var pendingSegments: [UUID: RecordingSegment] = [:]
    private var pendingFinishContinuations: [CheckedContinuation<Void, Never>] = []
    private var audioBoundary: AudioBoundary?

    var snapshotHandler: ((RollingBufferSnapshot) -> Void)?
    var protectedSegmentHandler: ((RecordingSegment) -> Void)?

    init(
        preRecordDuration: TimeInterval = 15,
        segmentDuration: TimeInterval = 2,
        outputDirectory: URL = RecordingRecoveryStore.segmentDirectory,
        segmentStore: SegmentStore = SegmentStore()
    ) {
        self.preRecordDuration = preRecordDuration
        self.segmentDuration = segmentDuration
        self.outputDirectory = outputDirectory
        self.segmentStore = segmentStore
    }

    func updatePreRecordDuration(_ duration: TimeInterval) {
        queue.async {
            guard !self.shouldProtectNewSegments else { return }
            self.preRecordDuration = duration
            self.segmentStore.removeExpired(olderThan: duration)
            self.publishSnapshot()
        }
    }

    /// 更新后续分段使用的实际帧率，需在启动缓存前调用。
    func updateFrameRate(_ frameRate: Int) {
        queue.async {
            self.frameRate = frameRate
        }
    }

    func start() {
        queue.async {
            guard !self.isRunning else { return }
            self.generation += 1
            self.isRunning = true
            self.startNewSegment(startedAt: Date())
            self.publishSnapshot()
        }
    }

    func append(_ sampleBuffer: CMSampleBuffer, mediaType: AVMediaType) {
        let retainedSampleBuffer = RetainedSampleBuffer(value: sampleBuffer)
        queue.async {
            let sampleBuffer = retainedSampleBuffer.value
            guard self.isRunning else { return }

            do {
                if mediaType == .audio, self.routeAudioBeforeCut(sampleBuffer) {
                    return
                }
                if mediaType == .video,
                   self.writer.shouldRotate(
                        before: sampleBuffer,
                        segmentDuration: self.segmentDuration
                   ) {
                    let cutPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                    self.rotateSegment(cutPTS: cutPTS)
                }
                try self.writer.append(sampleBuffer, mediaType: mediaType)
            } catch {
                self.recordSegmentFailure(error, operation: "appendSampleBuffer")
                self.finalizeAudioBoundary()
                self.writer.cancel()
                self.startNewSegment(startedAt: Date())
                return
            }

        }
    }

    func stop() {
        queue.async {
            guard self.isRunning else { return }
            self.generation += 1
            self.isRunning = false
            self.writer.cancel()
            self.audioBoundary?.writer.cancel()
            self.audioBoundary = nil
            self.currentSegmentStartedAt = nil
            self.shouldProtectNewSegments = false
            self.pendingSegments.removeAll()
            self.segmentStore.removeAllUnprotected()
            self.publishSnapshot()
        }
    }

    func capturePreRecordSegments(
        prepareForProtection: (([RecordingSegment]) throws -> Void)? = nil
    ) throws -> (segments: [RecordingSegment], timelineOffset: TimeInterval) {
        try queue.sync {
            let segments = segmentStore.segments(inLast: preRecordDuration)
            let pendingSegments = self.pendingSegments.values.sorted { $0.startedAt < $1.startedAt }
            try prepareForProtection?((segments + pendingSegments).sorted { $0.startedAt < $1.startedAt })
            segmentStore.protect(segments)
            shouldProtectNewSegments = true
            let currentDuration = writer.currentMediaDuration
            let timelineOffset = segments.reduce(0) { $0 + $1.duration }
                + pendingSegments.reduce(0) { $0 + $1.duration }
                + currentDuration
            return (segments, timelineOffset)
        }
    }

    func finishCurrentSegment() async -> RecordingSegment? {
        await withCheckedContinuation { continuation in
            queue.async {
                guard self.isRunning else {
                    continuation.resume(returning: nil)
                    return
                }

                self.isRunning = false
                self.finalizeAudioBoundary()
                let completedWriter = self.writer
                let currentGeneration = self.generation
                let segmentEndedAt = Date()
                if self.shouldProtectNewSegments,
                   let descriptor = completedWriter.segmentDescriptor(endedAt: segmentEndedAt) {
                    self.protectedSegmentHandler?(descriptor)
                }

                Task {
                    do {
                        let segment = try await completedWriter.finish(endedAt: segmentEndedAt)
                        self.queue.async {
                            guard self.generation == currentGeneration else {
                                try? FileManager.default.removeItem(at: segment.url)
                                continuation.resume(returning: nil)
                                return
                            }
                            self.segmentStore.add(segment)
                            if self.shouldProtectNewSegments {
                                self.segmentStore.protect([segment])
                                self.protectedSegmentHandler?(segment)
                            }
                            self.currentSegmentStartedAt = nil
                            self.publishSnapshot()
                            continuation.resume(returning: segment)
                        }
                    } catch {
                        self.queue.async {
                            self.recordSegmentFailure(error, operation: "finishCurrentSegment")
                            completedWriter.cancel()
                            self.currentSegmentStartedAt = nil
                            self.publishSnapshot()
                            continuation.resume(returning: nil)
                        }
                    }
                }
            }
        }
    }

    /// 完成当前片段并等待此前切片任务全部落盘，返回稳定片段快照。
    func finishAndDrain() async -> [RecordingSegment] {
        _ = await finishCurrentSegment()
        await waitForPendingFinishes()
        return allProtectedSegments()
    }

    func currentSegments() -> [RecordingSegment] {
        queue.sync {
            segmentStore.segments(inLast: preRecordDuration)
        }
    }

    func allSegments() -> [RecordingSegment] {
        queue.sync {
            segmentStore.allSegments()
        }
    }

    func allProtectedSegments() -> [RecordingSegment] {
        queue.sync {
            segmentStore.allProtectedSegments()
        }
    }

    /// 返回正式录像从最早受保护分段到当前 writer 的媒体时长。
    func currentProtectedTimelineDuration() -> TimeInterval {
        queue.sync {
            let completedDuration = segmentStore.allProtectedSegments().reduce(0) { $0 + $1.duration }
            let pendingDuration = pendingSegments.values.reduce(0) { $0 + $1.duration }
            return max(0, completedDuration + pendingDuration + writer.currentMediaDuration)
        }
    }

    func protect(_ segments: [RecordingSegment]) {
        queue.async {
            self.segmentStore.protect(segments)
        }
    }

    /// 页面销毁时在录制队列清除 UI 回调，解除状态对象引用链。
    func clearHandlers() {
        queue.async {
            self.snapshotHandler = nil
            self.protectedSegmentHandler = nil
        }
    }

    func clear(force: Bool = false) {
        queue.async {
            guard force || (!self.shouldProtectNewSegments && !self.segmentStore.hasProtectedSegments) else {
                self.diagnosticLogger.record(
                    .cameraOperationFailed,
                    level: .warning,
                    context: [
                        "operation": "clearRollingBuffer",
                        "mode": "segmented",
                        "reasonCode": "protectedSegments"
                    ],
                    throttleInterval: 30
                )
                return
            }
            self.generation += 1
            self.writer.cancel()
            self.audioBoundary?.writer.cancel()
            self.audioBoundary = nil
            self.currentSegmentStartedAt = nil
            self.isRunning = false
            self.shouldProtectNewSegments = false
            self.pendingSegments.removeAll()
            self.segmentStore.clear()
            self.publishSnapshot()
        }
    }

    private func rotateSegment(cutPTS: CMTime) {
        // 正常音频应在两次视频切点间越过边界；异常情况下先收束上一边界。
        finalizeAudioBoundary()
        let segmentEndedAt = Date()
        let completedWriter = writer
        let currentGeneration = generation
        let pendingSegment = completedWriter.segmentDescriptor(endedAt: segmentEndedAt)

        do {
            writer = try makeSegmentWriter(startedAt: segmentEndedAt)
            currentSegmentStartedAt = segmentEndedAt
        } catch {
            recordSegmentFailure(error, operation: "startNextSegment")
            currentSegmentStartedAt = Date()
            return
        }

        if let pendingSegment {
            pendingSegments[pendingSegment.id] = pendingSegment
            if shouldProtectNewSegments {
                protectedSegmentHandler?(pendingSegment)
            }
        }

        audioBoundary = AudioBoundary(
            writer: completedWriter,
            cutPTS: cutPTS,
            endedAt: segmentEndedAt,
            generation: currentGeneration,
            descriptor: pendingSegment
        )
    }

    /// 将晚于切片动作到达、但 PTS 仍早于切点的音频交给旧写入器。
    private func routeAudioBeforeCut(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let boundary = audioBoundary else { return false }
        let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard presentationTime.isNumeric else { return false }
        if CMTimeCompare(presentationTime, boundary.cutPTS) < 0 {
            do {
                try boundary.writer.append(sampleBuffer, mediaType: .audio)
            } catch {
                recordSegmentFailure(error, operation: "appendAudioBeforeCut")
                boundary.writer.cancel()
                if let descriptor = boundary.descriptor {
                    pendingSegments.removeValue(forKey: descriptor.id)
                }
                audioBoundary = nil
            }
            return true
        }
        finalizeAudioBoundary()
        return false
    }

    /// 音频越过切点后转移旧写入器所有权，并异步等待其完成落盘。
    private func finalizeAudioBoundary() {
        guard let boundary = audioBoundary else { return }
        audioBoundary = nil
        pendingFinishCount += 1
        Task {
            do {
                let segment = try await boundary.writer.finish(endedAt: boundary.endedAt)
                queue.async {
                    guard self.generation == boundary.generation else {
                        try? FileManager.default.removeItem(at: segment.url)
                        self.pendingSegments.removeValue(forKey: segment.id)
                        self.completePendingFinish()
                        return
                    }
                    self.segmentStore.add(segment)
                    if self.shouldProtectNewSegments {
                        self.segmentStore.protect([segment])
                        self.protectedSegmentHandler?(segment)
                    }
                    self.segmentStore.removeExpired(olderThan: self.preRecordDuration)
                    self.publishSnapshot()
                    self.pendingSegments.removeValue(forKey: segment.id)
                    self.completePendingFinish()
                }
            } catch {
                queue.async {
                    self.recordSegmentFailure(error, operation: "finishSegment")
                    boundary.writer.cancel()
                    if let descriptor = boundary.descriptor {
                        self.pendingSegments.removeValue(forKey: descriptor.id)
                    }
                    self.completePendingFinish()
                }
            }
        }
    }

    private func startNewSegment(startedAt: Date) {
        do {
            writer = try makeSegmentWriter(startedAt: startedAt)
            currentSegmentStartedAt = startedAt
        } catch {
            recordSegmentFailure(error, operation: "startSegmentWriter")
            writer.cancel()
            currentSegmentStartedAt = nil
            isRunning = false
            publishSnapshot()
        }
    }

    /// 等待切片时异步结束的旧写入器全部完成。
    private func waitForPendingFinishes() async {
        await withCheckedContinuation { continuation in
            queue.async {
                if self.pendingFinishCount == 0 {
                    continuation.resume()
                } else {
                    self.pendingFinishContinuations.append(continuation)
                }
            }
        }
    }

    /// 结束一个异步片段任务并唤醒等待导出的调用方。
    private func completePendingFinish() {
        pendingFinishCount = max(0, pendingFinishCount - 1)
        guard pendingFinishCount == 0 else { return }
        let continuations = pendingFinishContinuations
        pendingFinishContinuations.removeAll()
        continuations.forEach { $0.resume() }
    }

    /// 发布低频缓存快照，避免 UI 同步读取高频录制队列。
    private func publishSnapshot() {
        let statistics = segmentStore.statistics(inLast: preRecordDuration)
        let bytesPerSecond = statistics.duration > 0
            ? Double(statistics.bytes) / statistics.duration
            : nil
        snapshotHandler?(
            RollingBufferSnapshot(
                isRunning: isRunning,
                committedDuration: min(statistics.duration, preRecordDuration),
                targetDuration: preRecordDuration,
                completedBytes: statistics.bytes,
                bytesPerSecond: bytesPerSecond
            )
        )
    }

    /// 创建已准备接收 sample buffer 的独立片段写入器。
    private func makeSegmentWriter(startedAt: Date) throws -> SegmentWriter {
        let outputURL = outputDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mov")
        let writer = SegmentWriter(frameRate: frameRate)
        try writer.start(outputURL: outputURL, startedAt: startedAt)
        return writer
    }

    /// 根据片段是否已受正式录像保护，记录一次限频后的分段错误。
    private func recordSegmentFailure(_ error: Error, operation: String) {
        diagnosticLogger.record(
            shouldProtectNewSegments ? .recordingFailed : .cameraOperationFailed,
            error: error,
            context: ["operation": operation, "mode": "segmented"],
            throttleInterval: 30
        )
    }
}
