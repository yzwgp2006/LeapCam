import AVFoundation
import Combine
import CoreMedia
import FluidAudio
import Foundation

enum VoiceprintVerificationResult {
    case notRequired
    case accepted(score: Float)
    case rejected(score: Float)
    case unavailable(message: String)
}

@MainActor
final class VoiceprintService: NSObject, ObservableObject {
    static let shared = VoiceprintService()

    static let requiredSampleCount = 5

    @Published private(set) var sampleCount = 0
    @Published private(set) var isPreparing = false
    @Published private(set) var isRecording = false
    @Published private(set) var isProcessing = false
    @Published private(set) var isVerifying = false
    @Published private(set) var isEnrollmentActive = false
    @Published private(set) var statusMessage: String?
    @Published var isEnabled = false {
        didSet {
            UserDefaults.standard.set(isEnabled && isEnrolled, forKey: Self.enabledDefaultsKey)
            updateAudioCollection()
        }
    }

    var isEnrolled: Bool {
        sampleCount >= Self.requiredSampleCount
    }

    private static let enabledDefaultsKey = "voiceprintVerificationEnabled"
    private static let recordingDuration: TimeInterval = 4
    private let embeddingEngine = VoiceprintEmbeddingEngine()
    private let diagnosticLogger = DiagnosticLogger.shared
    private var profile: VoiceprintProfile?
    private var recorder: AVAudioRecorder?
    private var isCommandListening = false
    private var enrollmentGeneration = 0
    private var enrollmentTask: Task<Void, Never>?
    private var audioSessionOwnershipToken: UUID?

    /// 恢复本机声纹资料和启用状态。
    private override init() {
        super.init()
        if FileManager.default.fileExists(atPath: Self.profileURL.path) {
            do {
                profile = try Self.loadProfile()
            } catch {
                profile = nil
                diagnosticLogger.record(
                    .voiceprintOperationFailed,
                    error: error,
                    context: ["operation": "loadVoiceprintProfile"]
                )
            }
        }
        sampleCount = profile?.embeddings.count ?? 0
        isEnabled = isEnrolled && UserDefaults.standard.bool(forKey: Self.enabledDefaultsKey)
        updateAudioCollection()
    }

    /// 从安装包加载内置声纹模型。
    func prepareForVerification() async {
        guard isEnabled, !isPreparing else { return }
        isPreparing = true
        defer { isPreparing = false }

        do {
            try await embeddingEngine.prepare()
        } catch {
            diagnosticLogger.record(
                .voiceprintOperationFailed,
                error: error,
                context: ["operation": "prepareVerificationModel"]
            )
            statusMessage = "声纹模型加载失败：\(error.localizedDescription)"
        }
    }

    /// 开始采集一条固定时长的声纹样本。
    func recordEnrollmentSample() async {
        guard !isPreparing, !isRecording, !isProcessing else { return }
        guard sampleCount < Self.requiredSampleCount else {
            statusMessage = "声纹已经录入完成，如需更新请先重新录入。"
            return
        }

        isPreparing = true
        isEnrollmentActive = true
        statusMessage = "正在加载内置声纹模型…"
        enrollmentGeneration += 1
        let generation = enrollmentGeneration
        defer {
            if enrollmentGeneration == generation {
                isPreparing = false
                if !isRecording {
                    isEnrollmentActive = false
                }
            }
        }

        do {
            guard await PermissionCoordinator().requestMicrophone() else {
                throw PermissionError.microphoneDenied
            }
            guard enrollmentGeneration == generation, !Task.isCancelled else { return }
            try await embeddingEngine.prepare()
            guard enrollmentGeneration == generation, !Task.isCancelled else { return }
            try startRecorder()
        } catch {
            guard enrollmentGeneration == generation else { return }
            var context = ["operation": "startEnrollmentRecording"]
            if case PermissionError.microphoneDenied = error {
                context["reasonCode"] = "microphonePermission"
            }
            diagnosticLogger.record(
                .voiceprintOperationFailed,
                error: error,
                context: context
            )
            statusMessage = "声纹录入失败：\(error.localizedDescription)"
            releaseEnrollmentAudioSession(ifOwnedBy: audioSessionOwnershipToken)
        }
    }

    /// 取消当前声纹准备、录音或向量生成，并清理临时音频。
    func cancelEnrollment() {
        guard isPreparing || isRecording || isProcessing else { return }
        enrollmentGeneration += 1
        enrollmentTask?.cancel()
        enrollmentTask = nil

        let activeRecorder = recorder
        let temporaryURL = activeRecorder?.url
        recorder = nil
        activeRecorder?.stop()
        isPreparing = false
        isRecording = false
        isProcessing = false
        isEnrollmentActive = false
        statusMessage = "已取消声纹录入。"
        releaseEnrollmentAudioSession(ifOwnedBy: audioSessionOwnershipToken)
        if let temporaryURL {
            try? FileManager.default.removeItem(at: temporaryURL)
        }
    }

    /// 同步相机语音命令是否正在实际监听，仅在监听期间采集声纹音频。
    func setCommandListening(_ isListening: Bool) {
        guard isCommandListening != isListening else { return }
        isCommandListening = isListening
        updateAudioCollection()
    }

    /// 删除本机声纹模板和开关状态。
    func deleteVoiceprint() {
        cancelEnrollment()
        isEnabled = false
        profile = nil
        sampleCount = 0
        statusMessage = "声纹已删除。"
        if FileManager.default.fileExists(atPath: Self.profileURL.path) {
            do {
                try FileManager.default.removeItem(at: Self.profileURL)
            } catch {
                diagnosticLogger.record(
                    .voiceprintOperationFailed,
                    error: error,
                    context: ["operation": "deleteVoiceprintProfile"]
                )
            }
        }
        VoiceprintAudioBuffer.shared.clear()
    }

    /// 使用相机最近采集的口令音频验证说话人。
    func verifyRecentCommand() async -> VoiceprintVerificationResult {
        guard isEnabled else { return .notRequired }
        let samples = VoiceprintAudioBuffer.shared.takeRecentSamples()
        guard let profile, isEnrolled else {
            return .unavailable(message: "声纹尚未完成录入。")
        }
        guard !isVerifying else {
            return .unavailable(message: "正在验证上一条语音命令。")
        }

        guard samples.count >= 16_000 else {
            return .unavailable(message: "口令声音过短，请靠近手机后重试。")
        }

        isVerifying = true
        defer { isVerifying = false }

        do {
            let embedding = try await embeddingEngine.embedding(from: samples)
            let score = profile.similarity(to: embedding)
            if score >= profile.threshold {
                statusMessage = "声纹匹配通过"
                return .accepted(score: score)
            }
            statusMessage = "未匹配到本机用户，已忽略命令"
            return .rejected(score: score)
        } catch {
            diagnosticLogger.record(
                .voiceprintOperationFailed,
                error: error,
                context: ["operation": "verifyRecentCommand"]
            )
            let message = "声纹验证失败：\(error.localizedDescription)"
            statusMessage = message
            return .unavailable(message: message)
        }
    }

    /// 创建自动停止的本地 PCM 录音器。
    private func startRecorder() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: .defaultToSpeaker)
        try session.setActive(true)
        audioSessionOwnershipToken = UUID()

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("voiceprint-\(UUID().uuidString)")
            .appendingPathExtension("caf")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]

        let recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder.delegate = self
        recorder.isMeteringEnabled = true
        guard recorder.prepareToRecord(), recorder.record(forDuration: Self.recordingDuration) else {
            throw VoiceprintError.cannotStartRecording
        }

        self.recorder = recorder
        isRecording = true
        statusMessage = "录音中，请清晰说一遍当前提示口令…"
    }

    /// 仅由仍持有相同令牌的录入流程停用共享音频会话。
    private func releaseEnrollmentAudioSession(ifOwnedBy token: UUID?) {
        guard let token, audioSessionOwnershipToken == token else { return }
        audioSessionOwnershipToken = nil
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            diagnosticLogger.record(
                .voiceprintOperationFailed,
                error: error,
                context: ["operation": "releaseEnrollmentAudioSession"]
            )
        }
    }

    /// 根据声纹开关和命令监听状态更新实时缓冲。
    private func updateAudioCollection() {
        VoiceprintAudioBuffer.shared.setCollecting(isEnabled && isEnrolled && isCommandListening)
    }

    /// 将录音转换为声纹向量并更新本机模板。
    private func processEnrollmentRecording(at url: URL, generation: Int) async {
        isProcessing = true
        statusMessage = "正在生成声纹…"
        defer {
            if enrollmentGeneration == generation {
                isProcessing = false
                isEnrollmentActive = false
                enrollmentTask = nil
            }
            try? FileManager.default.removeItem(at: url)
        }

        do {
            let embedding = try await embeddingEngine.embedding(fromAudioFile: url)
            try Task.checkCancellation()
            guard enrollmentGeneration == generation else { return }
            var updatedProfile = profile ?? VoiceprintProfile(embeddings: [], threshold: 0.5)
            updatedProfile.embeddings.append(embedding)
            updatedProfile.recalculateThreshold()
            try Self.saveProfile(updatedProfile)

            profile = updatedProfile
            sampleCount = updatedProfile.embeddings.count
            if isEnrolled {
                isEnabled = true
                statusMessage = "声纹录入完成，已自动启用。"
            } else {
                statusMessage = "样本已保存，还需录入 \(Self.requiredSampleCount - sampleCount) 条。"
            }
        } catch {
            guard enrollmentGeneration == generation, !Task.isCancelled else { return }
            diagnosticLogger.record(
                .voiceprintOperationFailed,
                error: error,
                context: ["operation": "processEnrollmentSample"]
            )
            statusMessage = "样本无效：\(error.localizedDescription)"
        }
    }

    /// 返回应用支持目录中的声纹模板路径。
    private static var profileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SportCamera", isDirectory: true)
            .appendingPathComponent("Voiceprint", isDirectory: true)
            .appendingPathComponent("profile.json")
    }

    /// 加载已持久化的声纹向量。
    private static func loadProfile() throws -> VoiceprintProfile {
        let data = try Data(contentsOf: profileURL)
        return try JSONDecoder().decode(VoiceprintProfile.self, from: data)
    }

    /// 加密保护并保存声纹向量，不保留原始录音。
    private static func saveProfile(_ profile: VoiceprintProfile) throws {
        let directory = profileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(profile)
        try data.write(to: profileURL, options: .atomic)
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.complete],
            ofItemAtPath: profileURL.path
        )
    }
}

extension VoiceprintService: AVAudioRecorderDelegate {
    /// 接收录音完成事件，并在主线程启动声纹向量生成。
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let url = recorder.url
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.recorder === recorder else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            let generation = self.enrollmentGeneration
            let ownershipToken = self.audioSessionOwnershipToken
            self.recorder = nil
            self.isRecording = false
            self.releaseEnrollmentAudioSession(ifOwnedBy: ownershipToken)
            guard flag else {
                self.isEnrollmentActive = false
                self.statusMessage = "声纹录音未完成，请重试。"
                self.diagnosticLogger.record(
                    .voiceprintOperationFailed,
                    context: [
                        "operation": "finishEnrollmentRecording",
                        "reasonCode": "incompleteRecording"
                    ]
                )
                try? FileManager.default.removeItem(at: url)
                return
            }
            self.enrollmentTask = Task { @MainActor [weak self] in
                await self?.processEnrollmentRecording(at: url, generation: generation)
            }
        }
    }

    /// 接收录音编码错误，并在主线程清理本次录入状态。
    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        let url = recorder.url
        let message = error?.localizedDescription ?? "未知录音错误"
        Task { @MainActor [weak self] in
            guard let self, self.recorder === recorder else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            let ownershipToken = self.audioSessionOwnershipToken
            self.recorder = nil
            self.isRecording = false
            self.isProcessing = false
            self.isEnrollmentActive = false
            self.statusMessage = "声纹录音失败：\(message)"
            self.diagnosticLogger.record(
                .voiceprintOperationFailed,
                error: error,
                context: ["operation": "encodeEnrollmentRecording"]
            )
            self.releaseEnrollmentAudioSession(ifOwnedBy: ownershipToken)
            try? FileManager.default.removeItem(at: url)
        }
    }
}

/// 在相机音频回调中维护 16kHz 单声道滚动音频。
final class VoiceprintAudioBuffer: @unchecked Sendable {
    static let shared = VoiceprintAudioBuffer()

    private let converter = AudioConverter()
    private let converterLock = NSLock()
    private let lock = NSLock()
    private let diagnosticLogger = DiagnosticLogger.shared
    private let maximumSampleCount = 16_000 * 3
    private var samples: [Float] = []
    private var isCollecting = false
    private var collectionGeneration = 0

    /// 创建空的实时声纹音频缓冲。
    private init() {}

    /// 转换并追加一帧相机音频。
    func append(_ sampleBuffer: CMSampleBuffer) {
        lock.lock()
        guard isCollecting else {
            lock.unlock()
            return
        }
        let generation = collectionGeneration
        lock.unlock()

        let converted: [Float]
        do {
            converterLock.lock()
            defer { converterLock.unlock() }
            converted = try converter.resampleSampleBuffer(sampleBuffer)
        } catch {
            diagnosticLogger.record(
                .voiceprintOperationFailed,
                error: error,
                context: ["operation": "resampleCommandAudio"],
                throttleInterval: 30
            )
            return
        }
        guard !converted.isEmpty else { return }

        lock.lock()
        guard isCollecting, collectionGeneration == generation else {
            lock.unlock()
            return
        }
        samples.append(contentsOf: converted)
        if samples.count > maximumSampleCount + 16_000 {
            samples.removeFirst(samples.count - maximumSampleCount)
        }
        lock.unlock()
    }

    /// 根据声纹开关启停实时音频处理。
    func setCollecting(_ isCollecting: Bool) {
        lock.lock()
        if self.isCollecting == isCollecting {
            if !isCollecting {
                collectionGeneration &+= 1
                samples.removeAll(keepingCapacity: true)
            }
            lock.unlock()
            return
        }
        collectionGeneration &+= 1
        self.isCollecting = isCollecting
        if !isCollecting {
            samples.removeAll(keepingCapacity: true)
        }
        lock.unlock()
    }

    /// 原子取出最近约 3 秒口令尾部，取出后不再复用旧音频。
    func takeRecentSamples() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        let recentSamples = Array(samples.suffix(maximumSampleCount))
        collectionGeneration &+= 1
        samples.removeAll(keepingCapacity: true)
        return recentSamples
    }

    /// 清空上一段相机会话残留音频。
    func clear() {
        lock.lock()
        collectionGeneration &+= 1
        samples.removeAll(keepingCapacity: true)
        lock.unlock()
    }
}

private actor VoiceprintEmbeddingEngine {
    private var manager: DiarizerManager?
    private var prepareTask: Task<DiarizerModels, Error>?

    /// 从 App Bundle 加载模型，并初始化说话人向量提取器。
    func prepare() async throws {
        guard manager == nil else { return }

        let task: Task<DiarizerModels, Error>
        if let prepareTask {
            task = prepareTask
        } else {
            let newTask = Task {
                guard let segmentationURL = Bundle.main.url(
                    forResource: "pyannote_segmentation",
                    withExtension: "mlmodelc"
                ) else {
                    throw VoiceprintError.bundledModelMissing("pyannote_segmentation.mlmodelc")
                }
                guard let embeddingURL = Bundle.main.url(
                    forResource: "wespeaker_v2",
                    withExtension: "mlmodelc"
                ) else {
                    throw VoiceprintError.bundledModelMissing("wespeaker_v2.mlmodelc")
                }
                return try DiarizerModels.load(
                    localSegmentationModel: segmentationURL,
                    localEmbeddingModel: embeddingURL
                )
            }
            prepareTask = newTask
            task = newTask
        }

        do {
            let models = try await task.value
            if manager == nil {
                let manager = DiarizerManager()
                manager.initialize(models: models)
                self.manager = manager
            }
            prepareTask = nil
        } catch {
            prepareTask = nil
            throw error
        }
    }

    /// 从音频文件生成声纹向量。
    func embedding(fromAudioFile url: URL) async throws -> [Float] {
        let samples = try AudioConverter().resampleAudioFile(url)
        return try await embedding(from: samples)
    }

    /// 从 16kHz 单声道音频生成声纹向量。
    func embedding(from samples: [Float]) async throws -> [Float] {
        try await prepare()
        let speech = try Self.trimSilence(from: samples)
        guard let manager else { throw VoiceprintError.modelUnavailable }
        return try manager.extractSpeakerEmbedding(from: speech)
    }

    /// 按短时能量裁掉口令前后的静音，并保留少量上下文。
    private static func trimSilence(from samples: [Float]) throws -> [Float] {
        let frameSize = 320
        let padding = 3_200
        guard samples.count >= 16_000 else { throw VoiceprintError.audioTooShort }

        var energies: [Float] = []
        for start in stride(from: 0, to: samples.count - frameSize + 1, by: frameSize) {
            let frame = samples[start..<(start + frameSize)]
            let meanSquare = frame.reduce(Float.zero) { $0 + $1 * $1 } / Float(frameSize)
            energies.append(sqrt(meanSquare))
        }

        guard let peakEnergy = energies.max(), peakEnergy >= 0.006 else {
            throw VoiceprintError.audioTooQuiet
        }
        let threshold = max(0.006, min(0.03, peakEnergy * 0.2))
        guard let firstFrame = energies.firstIndex(where: { $0 >= threshold }),
              let lastFrame = energies.lastIndex(where: { $0 >= threshold }) else {
            throw VoiceprintError.audioTooQuiet
        }

        let start = max(0, firstFrame * frameSize - padding)
        let end = min(samples.count, (lastFrame + 1) * frameSize + padding)
        guard end - start >= 16_000 else { throw VoiceprintError.audioTooShort }
        return Array(samples[start..<end])
    }
}

private struct VoiceprintProfile: Codable {
    var embeddings: [[Float]]
    var threshold: Float

    /// 依据录入样本内部一致性生成宽松但有区分度的门槛。
    mutating func recalculateThreshold() {
        guard let centroid = normalizedCentroid else { return }
        let similarities = embeddings.map { Self.cosineSimilarity($0, centroid) }
        let lowestSimilarity = similarities.min() ?? 0.5
        threshold = min(0.62, max(0.42, lowestSimilarity - 0.08))
    }

    /// 计算待验证向量与主人声纹中心的余弦相似度。
    func similarity(to embedding: [Float]) -> Float {
        guard let centroid = normalizedCentroid else { return -1 }
        return Self.cosineSimilarity(embedding, centroid)
    }

    private var normalizedCentroid: [Float]? {
        guard let first = embeddings.first, !first.isEmpty,
              embeddings.allSatisfy({ $0.count == first.count }) else { return nil }

        var centroid = [Float](repeating: 0, count: first.count)
        for embedding in embeddings {
            for index in embedding.indices {
                centroid[index] += embedding[index]
            }
        }
        return Self.normalized(centroid)
    }

    /// 计算两个等长向量的余弦相似度。
    private static func cosineSimilarity(_ lhs: [Float], _ rhs: [Float]) -> Float {
        guard lhs.count == rhs.count,
              let normalizedLHS = normalized(lhs),
              let normalizedRHS = normalized(rhs) else { return -1 }
        return zip(normalizedLHS, normalizedRHS).reduce(Float.zero) { $0 + $1.0 * $1.1 }
    }

    /// 将非零向量归一化为单位向量。
    private static func normalized(_ values: [Float]) -> [Float]? {
        let magnitude = sqrt(values.reduce(Float.zero) { $0 + $1 * $1 })
        guard magnitude > 0 else { return nil }
        return values.map { $0 / magnitude }
    }
}

private enum VoiceprintError: LocalizedError {
    case cannotStartRecording
    case audioTooShort
    case audioTooQuiet
    case modelUnavailable
    case bundledModelMissing(String)

    /// 返回可直接展示给用户的声纹错误说明。
    var errorDescription: String? {
        switch self {
        case .cannotStartRecording:
            return "无法启动麦克风录音。"
        case .audioTooShort:
            return "有效声音不足 1 秒，请完整说出口令。"
        case .audioTooQuiet:
            return "声音太小，请靠近手机并清晰说出口令。"
        case .modelUnavailable:
            return "声纹模型尚未加载。"
        case .bundledModelMissing(let name):
            return "安装包缺少声纹模型：\(name)"
        }
    }
}
