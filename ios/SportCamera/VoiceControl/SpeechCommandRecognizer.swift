import AVFoundation
import Combine
import Foundation
import Speech

@MainActor
final class SpeechCommandRecognizer: ObservableObject {
    @Published private(set) var isListening = false
    @Published private(set) var lastTranscription: String?
    @Published private(set) var lastErrorDescription: String?

    var onStartCommand: (() -> Void)?
    var onStopCommand: (() -> Void)?
    /// 注册监听状态观察者，并立即回传当前实际状态。
    var onListeningStateChange: ((Bool) -> Void)? {
        didSet {
            onListeningStateChange?(isListening)
        }
    }

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh_CN"))
    private nonisolated let feeder = SpeechRequestFeeder()
    private var task: SFSpeechRecognitionTask?
    private var generation = 0
    private var lastTriggerDate = Date.distantPast
    private var shouldBeListening = false
    private var consecutiveFailureCount = 0
    private let maximumConsecutiveFailures = 5
    private let diagnosticLogger = DiagnosticLogger.shared

    /// 使用相机提供的音频流启动本地中文语音识别。
    func start(configuration: VoiceCommandConfiguration) throws {
        do {
            guard let recognizer, recognizer.supportsOnDeviceRecognition else {
                throw SpeechCommandError.onDeviceRecognitionUnavailable
            }
            guard recognizer.isAvailable else {
                throw SpeechCommandError.recognizerUnavailable
            }
            if let validationError = configuration.validationError {
                throw SpeechCommandError.invalidConfiguration(validationError.localizedDescription)
            }
            shouldBeListening = true
            consecutiveFailureCount = 0
            lastErrorDescription = nil
            replaceRecognitionTask(recognizer: recognizer, configuration: configuration)
        } catch {
            diagnosticLogger.record(
                .speechOperationFailed,
                error: error,
                context: ["operation": "startRecognition"]
            )
            throw error
        }
    }

    /// 将相机麦克风输出追加到当前语音识别请求。
    nonisolated func appendAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        feeder.append(sampleBuffer)
    }

    /// 停止当前语音识别任务并释放请求。
    func stop() {
        shouldBeListening = false
        consecutiveFailureCount = 0
        cancelRecognitionTask(clearTranscription: true, publishStoppedState: true)
    }

    /// 幂等发布当前任务是否实际接收音频，并同步声纹采集状态。
    private func setListeningState(_ isListening: Bool) {
        guard self.isListening != isListening else { return }
        self.isListening = isListening
        VoiceprintService.shared.setCommandListening(isListening)
        onListeningStateChange?(isListening)
    }

    /// 取消当前任务，供主动停止和内部重建共同使用。
    private func cancelRecognitionTask(
        clearTranscription: Bool,
        publishStoppedState: Bool
    ) {
        generation += 1
        task?.cancel()
        task = nil

        feeder.endAudio()

        if publishStoppedState {
            setListeningState(false)
        }
        if clearTranscription {
            lastTranscription = nil
        }
    }

    /// 创建新的转写任务，命令触发后重建任务以清除累积文本。
    private func replaceRecognitionTask(
        recognizer: SFSpeechRecognizer,
        configuration: VoiceCommandConfiguration
    ) {
        // 内部轮换请求时保持监听状态，避免在声纹验证消费前清空命令音频。
        cancelRecognitionTask(clearTranscription: false, publishStoppedState: false)
        guard shouldBeListening else { return }
        guard recognizer.isAvailable else {
            let error = SpeechCommandError.recognizerUnavailable
            lastErrorDescription = error.localizedDescription
            scheduleRestart(
                recognizer: recognizer,
                configuration: configuration,
                error: error,
                operation: "recognizerUnavailable"
            )
            return
        }

        let request = feeder.makeRequest(
            contextualStrings: startPhrases(for: configuration) + stopPhrases(for: configuration)
        )

        lastErrorDescription = nil
        generation += 1
        let currentGeneration = generation
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.generation == currentGeneration else { return }

                if let result {
                    let text = result.bestTranscription.formattedString
                    self.lastTranscription = text
                    if self.handle(text: text, configuration: configuration) {
                        self.consecutiveFailureCount = 0
                        self.replaceRecognitionTask(recognizer: recognizer, configuration: configuration)
                        return
                    }
                    if result.isFinal {
                        self.consecutiveFailureCount = 0
                        self.replaceRecognitionTask(recognizer: recognizer, configuration: configuration)
                        return
                    }
                }

                if let error {
                    self.lastErrorDescription = error.localizedDescription
                    self.scheduleRestart(
                        recognizer: recognizer,
                        configuration: configuration,
                        error: error,
                        operation: "recognitionTask"
                    )
                }
            }
        }
        setListeningState(true)
    }

    /// 识别服务短暂报错后自动恢复，主动关闭语音时不会重启。
    private func scheduleRestart(
        recognizer: SFSpeechRecognizer,
        configuration: VoiceCommandConfiguration,
        error: Error,
        operation: String
    ) {
        cancelRecognitionTask(clearTranscription: false, publishStoppedState: true)
        guard shouldBeListening else { return }
        consecutiveFailureCount += 1
        diagnosticLogger.record(
            .speechOperationFailed,
            error: error,
            context: [
                "operation": operation,
                "retryCount": String(consecutiveFailureCount)
            ]
        )
        guard consecutiveFailureCount < maximumConsecutiveFailures else {
            shouldBeListening = false
            lastErrorDescription = "语音识别连续失败，已停止自动重试。"
            return
        }
        let restartGeneration = generation
        let delay = min(8.0, 0.5 * pow(2.0, Double(consecutiveFailureCount - 1)))

        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self,
                  self.shouldBeListening,
                  self.generation == restartGeneration else { return }
            guard recognizer.isAvailable else {
                let error = SpeechCommandError.recognizerUnavailable
                self.lastErrorDescription = error.localizedDescription
                self.scheduleRestart(
                    recognizer: recognizer,
                    configuration: configuration,
                    error: error,
                    operation: "recognizerUnavailable"
                )
                return
            }
            self.replaceRecognitionTask(recognizer: recognizer, configuration: configuration)
        }
    }

    /// 匹配开始或停止口令，并返回是否已经触发命令。
    private func handle(text: String, configuration: VoiceCommandConfiguration) -> Bool {
        guard Date().timeIntervalSince(lastTriggerDate) > 1 else { return false }

        if containsAnyPhrase(in: text, phrases: stopPhrases(for: configuration)) {
            lastTriggerDate = Date()
            onStopCommand?()
            return true
        }
        if containsAnyPhrase(in: text, phrases: startPhrases(for: configuration)) {
            lastTriggerDate = Date()
            onStartCommand?()
            return true
        }
        return false
    }

    /// 返回当前配置的开始录制口令。
    private func startPhrases(for configuration: VoiceCommandConfiguration) -> [String] {
        [configuration.startPhrase]
    }

    /// 返回当前配置的停止录制口令。
    private func stopPhrases(for configuration: VoiceCommandConfiguration) -> [String] {
        [configuration.stopPhrase]
    }

    /// 判断转写文本中是否包含任一有效口令。
    private func containsAnyPhrase(in text: String, phrases: [String]) -> Bool {
        let normalizedText = VoiceCommandConfiguration.normalize(text)
        return phrases.contains { phrase in
            let normalizedPhrase = VoiceCommandConfiguration.normalize(phrase)
            return !normalizedPhrase.isEmpty && normalizedText.contains(normalizedPhrase)
        }
    }
}

enum SpeechCommandError: LocalizedError {
    case onDeviceRecognitionUnavailable
    case recognizerUnavailable
    case invalidConfiguration(String)

    /// 返回可直接展示给用户的语音识别错误说明。
    var errorDescription: String? {
        switch self {
        case .onDeviceRecognitionUnavailable:
            return "当前设备不支持本地中文语音识别。"
        case .recognizerUnavailable:
            return "语音识别服务当前不可用。"
        case .invalidConfiguration(let message):
            return message
        }
    }
}

/// 串行管理识别请求的创建、音频追加和结束。
private final class SpeechRequestFeeder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.sportcamera.speech-request-feeder")
    private var request: SFSpeechAudioBufferRecognitionRequest?

    /// 串行创建并保存新的本地语音识别请求。
    func makeRequest(contextualStrings: [String]) -> SFSpeechAudioBufferRecognitionRequest {
        queue.sync {
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.requiresOnDeviceRecognition = true
            request.taskHint = .confirmation
            request.contextualStrings = contextualStrings
            self.request = request
            return request
        }
    }

    /// 在调用期间同步消费样本，避免跨队列延长外部缓冲所有权。
    func append(_ sampleBuffer: CMSampleBuffer) {
        queue.sync {
            request?.appendAudioSampleBuffer(sampleBuffer)
        }
    }

    /// 串行结束并释放当前识别请求。
    func endAudio() {
        queue.sync {
            request?.endAudio()
            request = nil
        }
    }
}
