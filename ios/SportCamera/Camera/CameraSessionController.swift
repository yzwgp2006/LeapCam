@preconcurrency import AVFoundation
import Combine
import Foundation

enum CameraSessionError: LocalizedError {
    case deviceUnavailable
    case unsupportedPreset(String)
    case unsupportedFrameRate(Int, String)
    case cannotAddInput
    case cannotAddOutput
    case recordingUnavailable
    case recordingInProgress
    case torchUnavailable
    case unsupportedRotation(CGFloat)

    var errorDescription: String? {
        switch self {
        case .deviceUnavailable:
            return "当前设备没有可用摄像头。"
        case .unsupportedPreset(let presetName):
            return "当前设备不支持 \(presetName) 清晰度。"
        case .unsupportedFrameRate(let frameRate, let quality):
            return "当前镜头不支持 \(quality) \(frameRate)fps。"
        case .cannotAddInput:
            return "无法添加相机或麦克风输入。"
        case .cannotAddOutput:
            return "无法添加相机输出。"
        case .recordingUnavailable:
            return "相机会话尚未就绪，无法开始录像。"
        case .recordingInProgress:
            return "录像仍在开始、录制或封装中，暂时无法重配相机。"
        case .torchUnavailable:
            return "当前镜头不支持补光灯。"
        case .unsupportedRotation(let angle):
            return "当前镜头不支持 \(Int(angle.rounded()))° 视频旋转。"
        }
    }
}

struct FocusExposureLockResult: Sendable {
    let isLocked: Bool
    let isFocusLocked: Bool
    let isExposureLocked: Bool
}

/// 会话可变状态只在 `sessionQueue` 修改，发布状态和 UI 回调只在主线程修改。
final class CameraSessionController: NSObject, ObservableObject, @unchecked Sendable {
    private let diagnosticLogger = DiagnosticLogger.shared

    let session = AVCaptureSession()

    @Published private(set) var isRecording = false
    @Published private(set) var lastRecordedURL: URL?
    @Published private(set) var activeFrameRate = 30
    @Published private(set) var isFocusExposureLocked = false
    @Published private(set) var isFocusHardwareLocked = false

    var recordingFinishedHandler: ((Result<URL, Error>) -> Void)?
    var recordingStartedHandler: ((URL) -> Void)?
    var sampleBufferHandler: ((CMSampleBuffer, AVMediaType) -> Void)?
    var sessionInterruptedHandler: ((String) -> Void)?
    var sessionResumedHandler: (() -> Void)?
    var sessionRuntimeErrorHandler: ((String) -> Void)?

    private let sessionQueue = DispatchQueue(label: "com.sportcamera.session")
    private let dataOutputQueue = DispatchQueue(label: "com.sportcamera.sample-buffer")
    private let interruptionHandler = CameraInterruptionHandler()
    private let movieOutput = AVCaptureMovieFileOutput()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let audioDataOutput = AVCaptureAudioDataOutput()
    private var activeCamera: AVCaptureDevice?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var stopRecordingContinuations: [CheckedContinuation<URL?, Never>] = []
    private var movieRecordingState: MovieRecordingState = .idle
    private var shouldStopAfterStarting = false
    private var wantsSessionRunning = false

    private enum MovieRecordingState: Equatable {
        case idle
        case starting
        case recording
        case stopping
    }

    override init() {
        super.init()
        interruptionHandler.onInterrupted = { [weak self] message in
            guard let self else { return }
            self.diagnosticLogger.record(
                .cameraSessionInterrupted,
                context: ["state": "interrupted"]
            )
            Task { @MainActor in self.sessionInterruptedHandler?(message) }
        }
        interruptionHandler.onInterruptionEnded = { [weak self] in
            guard let self else { return }
            self.sessionQueue.async {
                if self.wantsSessionRunning, !self.session.isRunning {
                    self.session.startRunning()
                }
                Task { @MainActor in self.sessionResumedHandler?() }
            }
        }
        interruptionHandler.onRuntimeError = { [weak self] error in
            guard let self else { return }
            let message = error?.localizedDescription ?? "相机会话运行错误。"
            self.diagnosticLogger.record(
                .cameraOperationFailed,
                error: error,
                context: ["operation": "sessionRuntime"]
            )
            Task { @MainActor in self.sessionRuntimeErrorHandler?(message) }

            let avError = error as? AVError
            if avError?.code == .mediaServicesWereReset {
                self.sessionQueue.async {
                    if self.wantsSessionRunning, !self.session.isRunning {
                        self.session.startRunning()
                    }
                    Task { @MainActor in self.sessionResumedHandler?() }
                }
            }
        }
        interruptionHandler.register(session: session)
    }

    func configure(configuration: CameraConfiguration = CameraConfiguration()) async throws {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async {
                do {
                    try self.configureSession(configuration: configuration)
                    continuation.resume(returning: ())
                } catch {
                    self.diagnosticLogger.record(
                        .cameraOperationFailed,
                        error: error,
                        context: [
                            "operation": "configureSession",
                            "mode": configuration.lensMode.rawValue,
                            "quality": configuration.videoQuality.rawValue,
                            "frameRate": String(configuration.frameRate)
                        ]
                    )
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func startSession() {
        sessionQueue.async {
            self.wantsSessionRunning = true
            guard !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }

    func stopSession() {
        sessionQueue.async {
            self.wantsSessionRunning = false
            guard self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    private func configureSession(configuration: CameraConfiguration) throws {
        guard movieRecordingState == .idle else {
            throw CameraSessionError.recordingInProgress
        }
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        let preset = configuration.videoQuality.preset
        guard session.canSetSessionPreset(preset) else {
            throw CameraSessionError.unsupportedPreset(configuration.videoQuality.title)
        }
        session.sessionPreset = preset

        guard let camera = makeCameraDevice(for: configuration.position, lensMode: configuration.lensMode) else {
            throw CameraSessionError.deviceUnavailable
        }
        activeCamera = camera
        let rotationCoordinator = AVCaptureDevice.RotationCoordinator(
            device: camera,
            previewLayer: nil
        )
        self.rotationCoordinator = rotationCoordinator
        let captureRotationAngle = rotationCoordinator.videoRotationAngleForHorizonLevelCapture

        let cameraInput = try AVCaptureDeviceInput(device: camera)
        guard session.canAddInput(cameraInput) else { throw CameraSessionError.cannotAddInput }
        session.addInput(cameraInput)

        try configureFrameRate(
            for: camera,
            quality: configuration.videoQuality,
            frameRate: Int(configuration.frameRate)
        )

        if let microphone = AVCaptureDevice.default(for: .audio) {
            let microphoneInput = try AVCaptureDeviceInput(device: microphone)
            guard session.canAddInput(microphoneInput) else { throw CameraSessionError.cannotAddInput }
            session.addInput(microphoneInput)
        }

        guard session.canAddOutput(movieOutput) else { throw CameraSessionError.cannotAddOutput }
        session.addOutput(movieOutput)
        movieOutput.minFreeDiskSpaceLimit = 500 * 1024 * 1024

        videoDataOutput.alwaysDiscardsLateVideoFrames = true
        videoDataOutput.setSampleBufferDelegate(self, queue: dataOutputQueue)
        guard session.canAddOutput(videoDataOutput) else { throw CameraSessionError.cannotAddOutput }
        session.addOutput(videoDataOutput)

        audioDataOutput.setSampleBufferDelegate(self, queue: dataOutputQueue)
        guard session.canAddOutput(audioDataOutput) else { throw CameraSessionError.cannotAddOutput }
        session.addOutput(audioDataOutput)

        try applyCaptureRotation(captureRotationAngle)

        if let connection = movieOutput.connection(with: .video) {
            if connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = configuration.isStabilizationEnabled ? .standard : .off
            }
        }

        Task { @MainActor in
            self.activeFrameRate = Int(configuration.frameRate)
            self.isFocusExposureLocked = false
            self.isFocusHardwareLocked = false
        }
    }

    private func makeCameraDevice(for position: AVCaptureDevice.Position, lensMode: CameraLensMode) -> AVCaptureDevice? {
        let preferredTypes: [AVCaptureDevice.DeviceType]
        switch lensMode {
        case .wide:
            preferredTypes = [.builtInWideAngleCamera]
        case .ultraWide:
            preferredTypes = [.builtInUltraWideCamera]
        }

        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: preferredTypes,
            mediaType: .video,
            position: position
        )
        return discovery.devices.first
    }

    /// 不重建相机会话，按当前设备重力方向更新普通录像和预录制输出。
    func updateCaptureRotation() async throws {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async {
                do {
                    guard self.movieRecordingState == .idle else {
                        throw CameraSessionError.recordingInProgress
                    }
                    guard let rotationCoordinator = self.rotationCoordinator else {
                        throw CameraSessionError.deviceUnavailable
                    }
                    try self.applyCaptureRotation(
                        rotationCoordinator.videoRotationAngleForHorizonLevelCapture
                    )
                    continuation.resume(returning: ())
                } catch {
                    self.diagnosticLogger.record(
                        .cameraOperationFailed,
                        error: error,
                        context: ["operation": "updateCaptureRotation"]
                    )
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// 校验全部捕获连接后再统一设置角度，避免两条录像管线方向不一致。
    private func applyCaptureRotation(_ angle: CGFloat) throws {
        let connections = [
            movieOutput.connection(with: .video),
            videoDataOutput.connection(with: .video)
        ].compactMap { $0 }
        for connection in connections where !connection.isVideoRotationAngleSupported(angle) {
            throw CameraSessionError.unsupportedRotation(angle)
        }
        connections.forEach { $0.videoRotationAngle = angle }
    }

    private func configureFrameRate(
        for device: AVCaptureDevice,
        quality: CameraVideoQuality,
        frameRate: Int
    ) throws {
        guard let format = CameraCapabilityProvider().bestFormat(
            for: device,
            quality: quality,
            frameRate: frameRate
        ) else {
            throw CameraSessionError.unsupportedFrameRate(frameRate, quality.title)
        }

        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }

        device.activeFormat = format
        let duration = CMTime(value: 1, timescale: CMTimeScale(frameRate))
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
    }

    /// 启动普通录像；开始阶段收到的停止请求会在系统确认启动后立即执行。
    func startRecording(to outputURL: URL) {
        sessionQueue.async {
            guard self.session.isRunning, self.movieRecordingState == .idle else {
                let error = CameraSessionError.recordingUnavailable
                self.diagnosticLogger.record(
                    .recordingFailed,
                    error: error,
                    context: ["operation": "startRegular", "mode": "regular"]
                )
                Task { @MainActor in
                    self.lastRecordedURL = nil
                    self.recordingFinishedHandler?(.failure(error))
                }
                return
            }

            self.movieRecordingState = .starting
            self.shouldStopAfterStarting = false
            self.movieOutput.startRecording(to: outputURL, recordingDelegate: self)
        }
    }

    func stopRecording() {
        sessionQueue.async {
            switch self.movieRecordingState {
            case .starting:
                self.shouldStopAfterStarting = true
            case .recording:
                self.movieRecordingState = .stopping
                self.movieOutput.stopRecording()
            case .idle, .stopping:
                return
            }
        }
    }

    func stopRecordingAndWaitForURL() async -> URL? {
        await withCheckedContinuation { continuation in
            sessionQueue.async {
                switch self.movieRecordingState {
                case .starting:
                    self.stopRecordingContinuations.append(continuation)
                    self.shouldStopAfterStarting = true
                case .recording:
                    self.stopRecordingContinuations.append(continuation)
                    self.movieRecordingState = .stopping
                    self.movieOutput.stopRecording()
                case .stopping:
                    self.stopRecordingContinuations.append(continuation)
                case .idle:
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    func setTorchEnabled(_ isEnabled: Bool) async throws {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async {
                do {
                    guard let camera = self.activeCamera, camera.hasTorch else {
                        throw CameraSessionError.torchUnavailable
                    }

                    try camera.lockForConfiguration()
                    camera.torchMode = isEnabled ? .on : .off
                    camera.unlockForConfiguration()
                    continuation.resume(returning: ())
                } catch {
                    self.diagnosticLogger.record(
                        .cameraOperationFailed,
                        error: error,
                        context: ["operation": "setTorch"]
                    )
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// 在预览坐标对应的设备点执行一次自动对焦和自动曝光。
    func focusAndExpose(at devicePoint: CGPoint) async throws {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async {
                do {
                    guard let camera = self.activeCamera else {
                        throw CameraSessionError.deviceUnavailable
                    }
                    try camera.lockForConfiguration()
                    if camera.isFocusPointOfInterestSupported {
                        camera.focusPointOfInterest = devicePoint
                    }
                    if camera.isFocusModeSupported(.autoFocus) {
                        camera.focusMode = .autoFocus
                    } else if camera.isFocusModeSupported(.continuousAutoFocus) {
                        camera.focusMode = .continuousAutoFocus
                    }
                    if camera.isExposurePointOfInterestSupported {
                        camera.exposurePointOfInterest = devicePoint
                    }
                    if camera.isExposureModeSupported(.autoExpose) {
                        camera.exposureMode = .autoExpose
                    } else if camera.isExposureModeSupported(.continuousAutoExposure) {
                        camera.exposureMode = .continuousAutoExposure
                    }
                    camera.unlockForConfiguration()
                    Task { @MainActor in
                        self.isFocusExposureLocked = false
                        self.isFocusHardwareLocked = false
                        continuation.resume(returning: ())
                    }
                } catch {
                    self.diagnosticLogger.record(
                        .cameraOperationFailed,
                        error: error,
                        context: ["operation": "focusAndExpose"]
                    )
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// 锁定或恢复当前镜头的自动对焦和自动曝光，并返回硬件实际锁定结果。
    @discardableResult
    func setFocusExposureLocked(_ isLocked: Bool) async throws -> FocusExposureLockResult {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async {
                do {
                    guard let camera = self.activeCamera else {
                        throw CameraSessionError.deviceUnavailable
                    }
                    try camera.lockForConfiguration()
                    var focusLocked = false
                    var exposureLocked = false
                    if isLocked {
                        if camera.isFocusModeSupported(.locked) {
                            camera.focusMode = .locked
                            focusLocked = true
                        }
                        if camera.isExposureModeSupported(.locked) {
                            camera.exposureMode = .locked
                            exposureLocked = true
                        }
                    } else {
                        if camera.isFocusModeSupported(.continuousAutoFocus) {
                            camera.focusMode = .continuousAutoFocus
                        }
                        if camera.isExposureModeSupported(.continuousAutoExposure) {
                            camera.exposureMode = .continuousAutoExposure
                        }
                    }
                    camera.unlockForConfiguration()
                    let effectiveLocked = isLocked && (focusLocked || exposureLocked)
                    let result = FocusExposureLockResult(
                        isLocked: effectiveLocked,
                        isFocusLocked: focusLocked,
                        isExposureLocked: exposureLocked
                    )
                    Task { @MainActor in
                        self.isFocusExposureLocked = effectiveLocked
                        self.isFocusHardwareLocked = focusLocked
                        continuation.resume(returning: result)
                    }
                } catch {
                    self.diagnosticLogger.record(
                        .cameraOperationFailed,
                        error: error,
                        context: ["operation": "setFocusExposureLock"]
                    )
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// 页面销毁时清空 UI 和数据回调，避免控制器持有旧页面状态。
    @MainActor
    func clearHandlers() {
        recordingFinishedHandler = nil
        recordingStartedHandler = nil
        sessionInterruptedHandler = nil
        sessionResumedHandler = nil
        sessionRuntimeErrorHandler = nil
        dataOutputQueue.async {
            self.sampleBufferHandler = nil
        }
    }
}

extension CameraSessionController: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        if output === videoDataOutput {
            sampleBufferHandler?(sampleBuffer, .video)
        } else if output === audioDataOutput {
            sampleBufferHandler?(sampleBuffer, .audio)
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didDrop sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        if output === videoDataOutput {
            diagnosticLogger.record(
                .cameraOperationFailed,
                level: .warning,
                context: ["operation": "dropSampleBuffer", "state": "video"],
                throttleInterval: 30
            )
        } else if output === audioDataOutput {
            diagnosticLogger.record(
                .cameraOperationFailed,
                level: .warning,
                context: ["operation": "dropSampleBuffer", "state": "audio"],
                throttleInterval: 30
            )
        }
    }
}

extension CameraSessionController: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(
        _ output: AVCaptureFileOutput,
        didStartRecordingTo fileURL: URL,
        from connections: [AVCaptureConnection]
    ) {
        diagnosticLogger.record(
            .recordingStarted,
            context: [
                "fileName": fileURL.lastPathComponent,
                "mode": "regular"
            ]
        )
        sessionQueue.async {
            self.movieRecordingState = .recording
            if self.shouldStopAfterStarting {
                self.shouldStopAfterStarting = false
                self.movieRecordingState = .stopping
                self.movieOutput.stopRecording()
            }
        }
        Task { @MainActor in
            self.isRecording = true
            self.lastRecordedURL = nil
            self.recordingStartedHandler?(fileURL)
        }
    }

    func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: Error?
    ) {
        let recordedSuccessfully: Bool
        if let error = error as NSError? {
            recordedSuccessfully = error.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
        } else {
            recordedSuccessfully = true
        }
        if !recordedSuccessfully {
            diagnosticLogger.record(
                .recordingFailed,
                error: error,
                context: [
                    "operation": "finishRegular",
                    "fileName": outputFileURL.lastPathComponent,
                    "mode": "regular"
                ]
            )
        }
        sessionQueue.async {
            self.movieRecordingState = .idle
            self.shouldStopAfterStarting = false
            let continuations = self.stopRecordingContinuations
            self.stopRecordingContinuations.removeAll()
            let resultURL = recordedSuccessfully ? outputFileURL : nil
            continuations.forEach { $0.resume(returning: resultURL) }

            Task { @MainActor in
                self.isRecording = false
                self.lastRecordedURL = resultURL
                guard continuations.isEmpty else { return }
                if recordedSuccessfully {
                    self.recordingFinishedHandler?(.success(outputFileURL))
                } else {
                    self.recordingFinishedHandler?(.failure(error ?? CameraSessionError.recordingUnavailable))
                }
            }
        }
    }
}
