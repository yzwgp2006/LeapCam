import SwiftUI
import UIKit
import AVFoundation
import AudioToolbox

struct CameraView: View {
    @Binding var selectedSection: MainSection
    @Binding var selectedLensMode: CameraLensMode
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var powerMonitor: DevicePowerMonitor
    @StateObject private var cameraController = CameraSessionController()
    @StateObject private var recordingCoordinator = RecordingCoordinator()
    @StateObject private var speechCommandRecognizer = SpeechCommandRecognizer()
    @StateObject private var deviceHealthMonitor = DeviceHealthMonitor()
    @StateObject private var levelMonitor = LevelMonitor()
    @ObservedObject private var voiceprintService = VoiceprintService.shared
    @State private var rollingBufferRecorder = RollingBufferRecorder()
    @State private var isConfiguring = false
    @State private var isRollingBufferEnabled = false
    @State private var isExporting = false
    @State private var isTorchEnabled = false
    @State private var isPowerSaving = false
    @State private var brightnessBeforePowerSaving: CGFloat?
    @State private var recordingStartDate: Date?
    @State private var rollingBufferSnapshot = RollingBufferSnapshot.empty
    @State private var didHandleCriticalStorage = false
    @State private var regularRecoveryRegistered = false
    @State private var isRecoveryAlertPresented = false
    @State private var isRecoveryPending = false
    @State private var recoveryErrorMessage = ""
    @State private var focusIndicatorPoint: CGPoint?
    @State private var isControlsLocked = false
    @State private var automaticStopTask: Task<Void, Never>?
    @State private var deviceOrientation: CameraOrientation = .portrait
    @State private var captureOrientation: CameraOrientation = .portrait
    @State private var recordingMarkers: [RecordingMarker] = []
    @State private var recordingTimelineOffset: TimeInterval = 0
    @State private var isPreRecordDurationPickerPresented = false
    @State private var backgroundTaskIdentifier: UIBackgroundTaskIdentifier = .invalid
    @State private var focusRequestID: UUID?
    @State private var isTorchUpdating = false
    @State private var isFocusLockUpdating = false
    @State private var isSwitchingLens = false
    @State private var lifecycleOperationTask: Task<Void, Never>?
    @State private var cameraLifecycleGeneration = 0
    @State private var appliedPreRecordDuration: TimeInterval?
    @State private var pendingCaptureOrientation: CameraOrientation?
    @State private var isSessionInterrupted = false
    @State private var didRecognizeUnlockLongPress = false

    private let permissionCoordinator = PermissionCoordinator()
    private let storageMonitor = StorageMonitor()
    private let diagnosticLogger = DiagnosticLogger.shared

    var body: some View {
        GeometryReader { proxy in
            let topSafeArea = currentWindowSafeAreaInsets.top
            let bottomSafeArea = currentWindowSafeAreaInsets.bottom
            let bottomControlPadding = max(10, bottomSafeArea)
            let controlsHeight: CGFloat = 126 + bottomControlPadding
            let previewHeight = max(0, proxy.size.height - controlsHeight)

            ZStack(alignment: .top) {
                Color.black.ignoresSafeArea()

                if isPowerSaving {
                    PowerSavingView(
                        isRecording: recordingCoordinator.state == .recording || cameraController.isRecording,
                        remainingDuration: deviceHealthMonitor.estimatedRemainingDuration,
                        warning: deviceHealthMonitor.highestPriorityWarning
                    ) {
                        isPowerSaving = false
                    } stopRecording: {
                        Task { await stopAnyRecording() }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                } else {
                    CameraPreviewView(
                        session: cameraController.session,
                        onFocus: { devicePoint, viewPoint in
                            guard !isControlsLocked else { return }
                            focusIndicatorPoint = viewPoint
                            Task { await focusAndExpose(at: devicePoint) }
                        },
                        onVolumeUp: {
                            Task { await startFromPhysicalButton() }
                        },
                        onVolumeDown: {
                            Task { await stopFromPhysicalButton() }
                        }
                    )
                        .frame(width: proxy.size.width, height: previewHeight)
                        .clipped()

                    if appState.isGridEnabled {
                        GridOverlayView()
                            .frame(width: proxy.size.width, height: previewHeight)
                            .allowsHitTesting(false)
                    }

                    if let focusIndicatorPoint {
                        FocusIndicatorView(isLocked: cameraController.isFocusExposureLocked)
                            .position(focusIndicatorPoint)
                            .allowsHitTesting(false)
                    }

                    if appState.isLevelEnabled {
                        LevelOverlayView(
                            angleDegrees: levelMonitor.angleDegrees,
                            isLevel: levelMonitor.isLevel
                        )
                        .frame(width: proxy.size.width, height: previewHeight)
                        .allowsHitTesting(false)
                    }
                }

                if !isPowerSaving {
                    VStack(spacing: 0) {
                        topBar
                            .padding(.top, topSafeArea)
                        Spacer()
                    }
                    .frame(width: proxy.size.width, height: previewHeight)
                }

                recordingDurationOverlay
                    .padding(.top, topSafeArea + 116)
                    .frame(width: proxy.size.width, height: previewHeight, alignment: .top)

                if !isPowerSaving {
                    bottomBar
                        .frame(width: proxy.size.width, height: controlsHeight)
                        .background(.black)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
        }
        .background(.black)
        .ignoresSafeArea()
        .statusBarHidden(false)
        .persistentSystemOverlays(.visible)
        .task {
            InterfaceOrientationController.shared.lockToPortrait()
            appliedPreRecordDuration = appState.selectedPreRecordDuration
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            let initialOrientation = currentDeviceCameraOrientation ?? .portrait
            deviceOrientation = initialOrientation
            captureOrientation = initialOrientation
            levelMonitor.start(orientation: initialOrientation)
            deviceHealthMonitor.start(powerMonitor: powerMonitor)
            updateRecordingEstimate()
            let generation = advanceCameraLifecycleGeneration()
            let task = enqueueLifecycleOperation(generation: generation, requiresCurrentGeneration: true) {
                await recoverInterruptedRecordingIfNeeded()
                guard isCameraLifecycleCurrent(generation) else { return }
                await configureCameraIfNeeded(generation: generation)
            }
            await task.value
        }
        .onDisappear {
            _ = advanceCameraLifecycleGeneration()
            lifecycleOperationTask?.cancel()
            lifecycleOperationTask = nil
            automaticStopTask?.cancel()
            automaticStopTask = nil
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
            levelMonitor.stop()
            deviceHealthMonitor.stop()
            restorePowerSavingSideEffects()
            speechCommandRecognizer.stop()
            speechCommandRecognizer.onStartCommand = nil
            speechCommandRecognizer.onStopCommand = nil
            speechCommandRecognizer.onListeningStateChange = nil
            voiceprintService.setCommandListening(false)
            rollingBufferRecorder.stop()
            rollingBufferRecorder.clearHandlers()
            cameraController.stopSession()
            cameraController.clearHandlers()
            VoiceprintAudioBuffer.shared.clear()
        }
        .onChange(of: isPowerSaving) { _, newValue in
            applyPowerSavingSideEffects(isEnabled: newValue)
        }
        .onChange(of: appState.lastErrorMessage) { _, newValue in
            guard let newValue else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                if appState.lastErrorMessage == newValue {
                    appState.lastErrorMessage = nil
                }
            }
        }
        .onChange(of: appState.selectedPreRecordDuration) { _, newValue in
            if isRecordingConfigurationLocked {
                guard let appliedPreRecordDuration,
                      appliedPreRecordDuration != newValue else { return }
                appState.selectedPreRecordDuration = appliedPreRecordDuration
                appState.lastErrorMessage = "录像保存完成前不能修改预录制时长。"
                return
            }
            appliedPreRecordDuration = newValue
            if newValue > 0 {
                rollingBufferRecorder.updatePreRecordDuration(newValue)
                startPreRecordingIfNeeded()
            } else {
                rollingBufferRecorder.clear()
                isRollingBufferEnabled = false
            }
        }
        .onChange(of: appState.selectedVideoQuality) { _, _ in
            updateRecordingEstimate()
        }
        .onChange(of: deviceHealthMonitor.isStorageCritical) { _, isCritical in
            if isCritical {
                guard !didHandleCriticalStorage else { return }
                didHandleCriticalStorage = true
                Task { await handleCriticalStorage() }
            } else {
                didHandleCriticalStorage = false
            }
        }
        .onChange(of: appState.isVoiceControlEnabled) { _, isEnabled in
            if isEnabled, scenePhase == .active, selectedSection == .camera {
                Task { await startVoiceRecognition() }
            } else {
                speechCommandRecognizer.stop()
                voiceprintService.setCommandListening(false)
            }
        }
        .onChange(of: scenePhase) { _, newValue in
            let generation = advanceCameraLifecycleGeneration()
            if newValue == .background {
                _ = enqueueLifecycleOperation(
                    generation: generation,
                    requiresCurrentGeneration: false
                ) {
                    await handleAppDidEnterBackground()
                }
            } else if newValue == .active {
                _ = enqueueLifecycleOperation(
                    generation: generation,
                    requiresCurrentGeneration: true
                ) {
                    await recoverInterruptedRecordingIfNeeded()
                    guard isCameraLifecycleCurrent(generation) else { return }
                    await configureCameraIfNeeded(generation: generation)
                }
            } else {
                speechCommandRecognizer.stop()
                voiceprintService.setCommandListening(false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            Task { await handleDeviceOrientationChange() }
        }
        .confirmationDialog("选择预录制时长", isPresented: $isPreRecordDurationPickerPresented, titleVisibility: .visible) {
            ForEach(preRecordDurationOptions, id: \.duration) { option in
                Button(option.title) {
                    guard !isRecordingConfigurationLocked else {
                        appState.lastErrorMessage = "录像保存完成前不能修改预录制时长。"
                        return
                    }
                    appState.selectedPreRecordDuration = option.duration
                    appState.lastErrorMessage = nil
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("非禁用时会自动缓存触发前画面。")
        }
        .alert("发现未完成录像", isPresented: $isRecoveryAlertPresented) {
            Button("重新检查并修复") {
                Task { await recoverInterruptedRecordingIfNeeded() }
            }
            Button("删除残留", role: .destructive) {
                discardPendingRecovery()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(recoveryErrorMessage)
        }
    }

    private var preRecordDurationOptions: [(title: String, duration: TimeInterval)] {
        [
            ("禁用", 0),
            ("5 秒", 5),
            ("10 秒", 10),
            ("15 秒", 15),
            ("30 秒", 30),
            ("1 分钟", 60),
            ("2 分钟", 120)
        ]
    }

    private var isActivelyRecording: Bool {
        recordingCoordinator.state == .recording
            || cameraController.isRecording
            || (regularRecoveryRegistered && appState.recordingState == .recording)
    }

    private var isRecordingConfigurationLocked: Bool {
        isActivelyRecording
            || isExporting
            || appState.recordingState == .finishing
            || appState.recordingState == .exporting
    }

    private var topBar: some View {
        VStack(spacing: 6) {
            SectionSwitchBar(selectedSection: $selectedSection)

            HStack(spacing: 8) {
                Text("\(appState.selectedVideoQuality.title) \(appState.selectedFrameRate)fps")
                Spacer()
                if let remainingDuration = deviceHealthMonitor.estimatedRemainingDuration {
                    Text("约可录 \(formattedRemainingDuration(remainingDuration))")
                }
            }

            if appState.selectedPreRecordDuration > 0 {
                HStack(spacing: 8) {
                    Text(rollingBufferSnapshot.isReady ? "预录制已就绪" : "正在建立预录制缓存")
                    ProgressView(value: rollingBufferSnapshot.progress)
                        .tint(rollingBufferSnapshot.isReady ? Color(red: 0.36, green: 0.85, blue: 0.78) : .orange)
                }
            }

            if let warning = deviceHealthMonitor.highestPriorityWarning {
                Label(warning.message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if appState.isVoiceControlEnabled, let voiceRecognitionStatus {
                Text(voiceRecognitionStatus)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(.black.opacity(0.68))
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if let error = appState.lastErrorMessage {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .padding(8)
                    .background(.red.opacity(0.75), in: Capsule())
            }

            if isExporting {
                Text("正在保存视频…")
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.gray.opacity(0.72), in: Capsule())
            }

            HStack(spacing: 14) {
                Group {
                    Button {
                        Task { await switchLensMode() }
                    } label: {
                        Label(selectedLensMode.title, systemImage: selectedLensMode.systemImageName)
                            .labelStyle(.iconOnly)
                            .font(.system(size: 24, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .background(.black.opacity(0.48), in: Circle())
                    }
                    .accessibilityLabel(selectedLensMode.title)

                    Button {
                        Task { await toggleTorch() }
                    } label: {
                        Label(isTorchEnabled ? "关闭补光" : "开启补光", systemImage: isTorchEnabled ? "flashlight.on.fill" : "flashlight.off.fill")
                            .labelStyle(.iconOnly)
                            .font(.system(size: 24, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .background(.black.opacity(0.48), in: Circle())
                    }

                    Button {
                        Task { await toggleFocusExposureLock() }
                    } label: {
                        Label(
                            cameraController.isFocusExposureLocked ? "解除对焦曝光锁定" : "锁定对焦曝光",
                            systemImage: "scope"
                        )
                        .labelStyle(.iconOnly)
                        .font(.system(size: 23, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .background(
                            cameraController.isFocusExposureLocked
                                ? .orange.opacity(0.9)
                                : .black.opacity(0.48),
                            in: Circle()
                        )
                    }
                    .accessibilityLabel(cameraController.isFocusExposureLocked ? "解除对焦曝光锁定" : "锁定对焦曝光")

                    Button {
                        isPowerSaving = true
                    } label: {
                        Label("省电", systemImage: "moon.fill")
                            .labelStyle(.iconOnly)
                            .font(.system(size: 24, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .background(.black.opacity(0.48), in: Circle())
                    }

                    Button {
                        guard !isRecordingConfigurationLocked else {
                            appState.lastErrorMessage = "录像保存完成前不能修改预录制时长。"
                            return
                        }
                        isPreRecordDurationPickerPresented = true
                    } label: {
                        Label(appState.selectedPreRecordDuration > 0 ? "预录制已开启" : "预录制已禁用", systemImage: appState.selectedPreRecordDuration > 0 ? "arrow.counterclockwise.circle.fill" : "arrow.counterclockwise.circle")
                            .labelStyle(.iconOnly)
                            .font(.system(size: 24, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .background(.black.opacity(0.48), in: Circle())
                            .overlay {
                                if appState.selectedPreRecordDuration > 0 {
                                    Circle()
                                        .stroke(.white.opacity(0.2), lineWidth: 2)
                                    Circle()
                                        .trim(from: 0, to: rollingBufferSnapshot.progress)
                                        .stroke(
                                            rollingBufferSnapshot.isReady
                                                ? Color(red: 0.36, green: 0.85, blue: 0.78)
                                                : .orange,
                                            style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                                        )
                                        .rotationEffect(.degrees(-90))
                                }
                            }
                            .overlay(alignment: .bottomTrailing) {
                                if appState.selectedPreRecordDuration > 0 {
                                    Text(compactPreRecordDuration(appState.selectedPreRecordDuration))
                                        .font(.system(size: 10, weight: .bold, design: .rounded))
                                        .foregroundStyle(Color(red: 0.04, green: 0.13, blue: 0.17))
                                        .padding(.horizontal, 5)
                                        .frame(minWidth: 24, minHeight: 18)
                                        .background(
                                            rollingBufferSnapshot.isReady
                                                ? Color(red: 0.36, green: 0.85, blue: 0.78)
                                                : .orange,
                                            in: Capsule()
                                        )
                                        .offset(x: 5, y: 3)
                                }
                            }
                    }
                    .disabled(isRecordingConfigurationLocked)
                    .opacity(isRecordingConfigurationLocked ? 0.42 : 1)
                }
                .disabled(isControlsLocked)
                .opacity(isControlsLocked ? 0.42 : 1)

                Button {
                    guard !didRecognizeUnlockLongPress, !isControlsLocked else { return }
                    isControlsLocked = true
                } label: {
                    Label(
                        isControlsLocked ? "长按解除操作锁" : "锁定拍摄辅助按钮",
                        systemImage: isControlsLocked ? "lock.fill" : "lock.open.fill"
                    )
                    .labelStyle(.iconOnly)
                    .font(.system(size: 22, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(
                        isControlsLocked ? .orange.opacity(0.9) : .black.opacity(0.48),
                        in: Circle()
                    )
                }
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.8).onEnded { _ in
                        guard isControlsLocked else { return }
                        didRecognizeUnlockLongPress = true
                        isControlsLocked = false
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(200))
                            didRecognizeUnlockLongPress = false
                        }
                    }
                )
                .accessibilityLabel(isControlsLocked ? "长按解除操作锁" : "锁定拍摄辅助按钮")
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .shadow(color: .black.opacity(0.35), radius: 5, y: 2)

            HStack(spacing: 26) {
                if isActivelyRecording {
                    Button(action: addRecordingMarker) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(Color(red: 0.36, green: 0.85, blue: 0.78))
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.12), in: Circle())
                    }
                    .accessibilityLabel("标记当前时刻")
                }

                Button {
                    Task { await toggleRecording() }
                } label: {
                    Circle()
                            .fill(isActivelyRecording ? .white : .red)
                        .frame(width: 64, height: 64)
                        .overlay(Circle().stroke(.white, lineWidth: isActivelyRecording ? 2 : 4))
                        .overlay {
                            if isActivelyRecording {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(.red)
                                    .frame(width: 22, height: 22)
                            }
                        }
                }
                .disabled(isExporting)
                .accessibilityLabel(isActivelyRecording ? "停止录制" : "开始录制")
                .shadow(color: .black.opacity(0.35), radius: 5, y: 2)

                if isActivelyRecording {
                    Text("\(recordingMarkers.count)")
                        .font(.system(size: 16, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.horizontal, 10)
        .padding(.bottom, max(10, currentWindowSafeAreaInsets.bottom - 18))
    }

    @ViewBuilder
    private var recordingDurationOverlay: some View {
        if let recordingStartDate, !isPowerSaving {
            TimelineView(.periodic(from: recordingStartDate, by: 1)) { context in
                HStack(spacing: 12) {
                    Circle()
                        .fill(.red)
                        .frame(width: 8, height: 8)

                    Text(formattedRecordingDuration(from: recordingStartDate, to: context.date))
                        .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                }
                .padding(.leading, 13)
                .padding(.trailing, 16)
                .padding(.vertical, 6)
                .background(.black.opacity(0.58), in: Capsule())
            }
        }
    }

    private var currentWindowSafeAreaInsets: UIEdgeInsets {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }?
            .safeAreaInsets ?? .zero
    }

    private var currentDeviceCameraOrientation: CameraOrientation? {
        CameraOrientation(deviceOrientation: UIDevice.current.orientation)
    }

    private func formattedRecordingDuration(from startDate: Date, to currentDate: Date) -> String {
        let elapsedSeconds = max(0, Int(currentDate.timeIntervalSince(startDate)))
        let minutes = elapsedSeconds / 60
        let seconds = elapsedSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    private func compactPreRecordDuration(_ duration: TimeInterval) -> String {
        let seconds = Int(duration)
        if seconds >= 60 {
            return "\(seconds / 60)m"
        }
        return "\(seconds)s"
    }

    private func formattedRemainingDuration(_ duration: TimeInterval) -> String {
        let totalMinutes = max(0, Int(duration) / 60)
        if totalMinutes >= 60 {
            return "\(totalMinutes / 60)h\(totalMinutes % 60)m"
        }
        return "\(totalMinutes)m"
    }

    private var voiceRecognitionStatus: String? {
        if voiceprintService.isVerifying {
            return "语音：正在验证声纹…"
        }
        guard speechCommandRecognizer.isListening else {
            if let error = speechCommandRecognizer.lastErrorDescription {
                return "语音错误：\(error)"
            }
            return "语音：未启动"
        }
        guard let transcription = speechCommandRecognizer.lastTranscription,
              !transcription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let voiceprintStatus = voiceprintService.isEnabled ? " · 声纹已开启" : ""
        return "语音：\(transcription)\(voiceprintStatus)"
    }

    private func stopRollbackRecording() async {
        guard !isExporting else { return }
        cancelAutomaticStop()
        isExporting = true
        playRecordingStopFeedback()
        recordingStartDate = nil
        appState.recordingState = .finishing
        do {
            _ = try await recordingCoordinator.stopAndExport(
                rollingBufferRecorder: rollingBufferRecorder,
                repository: appState.recordingRepository,
                preRecordDuration: appState.selectedPreRecordDuration,
                resolution: appState.selectedVideoQuality.resolution,
                fps: appState.selectedFrameRate,
                markers: recordingMarkers
            )
            isRollingBufferEnabled = false
            appState.recordingState = .idle
            appState.lastErrorMessage = nil
            recordingMarkers.removeAll()
            if canRestartCaptureAfterSaving, captureOrientation != deviceOrientation {
                await requestCaptureOrientation(deviceOrientation)
            } else if canRestartCaptureAfterSaving {
                startPreRecordingIfNeeded()
            }
        } catch {
            isRollingBufferEnabled = false
            recordingCoordinator.transition(to: .failed)
            presentRecoveryFailure(error)
        }
        isExporting = false
    }

    private func toggleRecording() async {
        guard !isExporting else { return }
        if isActivelyRecording {
            await stopAnyRecording()
        } else {
            await startAnyRecording()
        }
    }

    private func startAnyRecording() async {
        guard !isExporting else { return }
        guard !isActivelyRecording else { return }
        guard scenePhase == .active else { return }
        guard !isRecoveryPending else {
            appState.lastErrorMessage = "请先恢复或删除上次未完成的录像。"
            isRecoveryAlertPresented = true
            return
        }
        switch appState.recordingState {
        case .idle, .buffering, .bufferReady:
            break
        default:
            appState.lastErrorMessage = "相机当前状态无法开始录像，请先处理提示。"
            return
        }
        let exportReserve = Int64(750 * 1024 * 1024)
        let bufferedVideoReserve = isRollingBufferEnabled ? rollingBufferSnapshot.completedBytes : 0
        guard storageMonitor.hasEnoughSpace(minimumBytes: exportReserve + bufferedVideoReserve) else {
            appState.lastErrorMessage = "存储空间不足，无法开始录制。"
            return
        }

        if isRollingBufferEnabled {
            do {
                recordingTimelineOffset = try recordingCoordinator.triggerRecording(
                    rollingBufferRecorder: rollingBufferRecorder,
                    preRecordDuration: appState.selectedPreRecordDuration,
                    resolution: appState.selectedVideoQuality.resolution,
                    fps: appState.selectedFrameRate,
                    cameraPosition: "back"
                )
                recordingStartDate = Date()
                recordingMarkers.removeAll()
                appState.recordingState = .recording
                appState.lastErrorMessage = nil
                playRecordingStartFeedback()
                scheduleAutomaticStopIfNeeded()
            } catch {
                diagnosticLogger.record(
                    .recordingFailed,
                    error: error,
                    context: [
                        "operation": "beginRegularRecovery",
                        "mode": "regular",
                        "quality": appState.selectedVideoQuality.resolution,
                        "frameRate": String(appState.selectedFrameRate)
                    ]
                )
                appState.lastErrorMessage = error.localizedDescription
            }
        } else {
            do {
                let outputURL = RecordingRecoveryStore.regularDirectory
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension("mov")
                try RecordingRecoveryStore.shared.beginRegular(
                    fileURL: outputURL,
                    resolution: appState.selectedVideoQuality.resolution,
                    fps: appState.selectedFrameRate,
                    cameraPosition: "back"
                )
                regularRecoveryRegistered = true
                recordingStartDate = nil
                recordingTimelineOffset = 0
                recordingMarkers.removeAll()
                appState.recordingState = .recording
                appState.lastErrorMessage = nil
                cameraController.startRecording(to: outputURL)
            } catch {
                appState.lastErrorMessage = error.localizedDescription
            }
        }
    }

    private func stopAnyRecording() async {
        guard !isExporting else { return }
        cancelAutomaticStop()
        if cameraController.isRecording || regularRecoveryRegistered {
            playRecordingStopFeedback()
            cameraController.stopRecording()
            recordingStartDate = nil
            appState.recordingState = .finishing
        } else if recordingCoordinator.state == .recording {
            await stopRollbackRecording()
        }
    }

    /// 使用音量加键开始录制，仅在相机页前台响应。
    private func startFromPhysicalButton() async {
        guard scenePhase == .active, selectedSection == .camera else { return }
        await startAnyRecording()
    }

    /// 使用音量减键停止录制，仅在相机页前台响应。
    private func stopFromPhysicalButton() async {
        guard scenePhase == .active, selectedSection == .camera else { return }
        await stopAnyRecording()
    }

    /// 推进相机页面生命周期代次，使旧的异步启动流程失效。
    @MainActor
    private func advanceCameraLifecycleGeneration() -> Int {
        cameraLifecycleGeneration &+= 1
        return cameraLifecycleGeneration
    }

    /// 将前后台操作追加到同一任务链，确保后台保存先于前台重启完成。
    @MainActor
    private func enqueueLifecycleOperation(
        generation: Int,
        requiresCurrentGeneration: Bool,
        operation: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never> {
        let previousTask = lifecycleOperationTask
        let task = Task { @MainActor in
            if let previousTask {
                await previousTask.value
            }
            guard !Task.isCancelled else { return }
            if requiresCurrentGeneration {
                guard isCameraLifecycleCurrent(generation) else { return }
            }
            await operation()
        }
        lifecycleOperationTask = task
        return task
    }

    /// 判断异步启动结果是否仍属于当前可见的前台相机页面。
    @MainActor
    private func isCameraLifecycleCurrent(_ generation: Int) -> Bool {
        !Task.isCancelled
            && cameraLifecycleGeneration == generation
            && selectedSection == .camera
            && scenePhase == .active
    }

    private var canRestartCaptureAfterSaving: Bool {
        scenePhase == .active && selectedSection == .camera && !isSessionInterrupted
    }

    /// 中断时结束正式录像或封口预录缓存，避免中断前后样本写入同一分段。
    @MainActor
    private func handleSessionInterruption(message: String) async {
        appState.lastErrorMessage = message
        guard !isSessionInterrupted else { return }
        isSessionInterrupted = true
        cancelAutomaticStop()
        speechCommandRecognizer.stop()
        voiceprintService.setCommandListening(false)

        if cameraController.isRecording || regularRecoveryRegistered {
            recordingStartDate = nil
            appState.recordingState = .finishing
            cameraController.stopRecording()
        } else if recordingCoordinator.state == .recording {
            await stopRollbackRecording()
        } else {
            if isRollingBufferEnabled {
                rollingBufferRecorder.stop()
                isRollingBufferEnabled = false
                rollingBufferSnapshot = .empty
            }
            appState.recordingState = .interrupted
        }
    }

    /// 会话恢复后只在当前前台相机页重建新的预录分段。
    @MainActor
    private func handleSessionResumed() async {
        isSessionInterrupted = false
        guard scenePhase == .active, selectedSection == .camera else { return }
        guard !isExporting,
              !isActivelyRecording,
              appState.recordingState != .finishing,
              appState.recordingState != .exporting,
              !isRecoveryPending else { return }
        startPreRecordingIfNeeded()
        appState.recordingState = isRollingBufferEnabled ? .buffering : .idle
        appState.lastErrorMessage = nil
        if appState.isVoiceControlEnabled {
            await startVoiceRecognition()
        }
    }

    @MainActor
    private func handleAppDidEnterBackground() async {
        cancelAutomaticStop()
        beginBackgroundSaveTask()
        defer { endBackgroundSaveTask() }

        speechCommandRecognizer.stop()
        voiceprintService.setCommandListening(false)
        restorePowerSavingSideEffects()
        isPowerSaving = false

        if cameraController.isRecording || regularRecoveryRegistered {
            playRecordingStopFeedback()
            appState.recordingState = .finishing
            recordingStartDate = nil
            if let outputURL = await cameraController.stopRecordingAndWaitForURL() {
                await saveRegularRecording(from: outputURL)
            } else {
                presentRecoveryFailureMessage("App 已进入后台，录像保存失败。")
            }
        } else if recordingCoordinator.state == .recording {
            await stopRollbackRecording()
        }

        rollingBufferRecorder.stop()
        isRollingBufferEnabled = false
        VoiceprintAudioBuffer.shared.clear()
        cameraController.stopSession()
    }

    @MainActor
    private func beginBackgroundSaveTask() {
        guard backgroundTaskIdentifier == .invalid else { return }
        backgroundTaskIdentifier = UIApplication.shared.beginBackgroundTask(withName: "FinishRecording") {
            endBackgroundSaveTask()
        }
    }

    @MainActor
    private func endBackgroundSaveTask() {
        guard backgroundTaskIdentifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskIdentifier)
        backgroundTaskIdentifier = .invalid
    }

    @MainActor
    private func toggleTorch() async {
        guard !isTorchUpdating else { return }
        isTorchUpdating = true
        defer { isTorchUpdating = false }
        let targetState = !isTorchEnabled
        do {
            try await cameraController.setTorchEnabled(targetState)
            isTorchEnabled = targetState
        } catch {
            appState.lastErrorMessage = error.localizedDescription
        }
    }

    /// 在用户点击的位置执行对焦和曝光，并短暂显示对焦框。
    @MainActor
    private func focusAndExpose(at devicePoint: CGPoint) async {
        let requestID = UUID()
        focusRequestID = requestID
        do {
            try await cameraController.focusAndExpose(at: devicePoint)
            try? await Task.sleep(for: .seconds(1.2))
            if focusRequestID == requestID, !cameraController.isFocusExposureLocked {
                focusIndicatorPoint = nil
            }
        } catch {
            appState.lastErrorMessage = error.localizedDescription
        }
    }

    /// 切换当前镜头的 AE/AF 锁定状态。
    @MainActor
    private func toggleFocusExposureLock() async {
        guard !isFocusLockUpdating else { return }
        isFocusLockUpdating = true
        defer { isFocusLockUpdating = false }
        let targetState = !cameraController.isFocusExposureLocked
        do {
            try await cameraController.setFocusExposureLocked(targetState)
            if !targetState {
                focusIndicatorPoint = nil
                focusRequestID = nil
            }
        } catch {
            appState.lastErrorMessage = error.localizedDescription
        }
    }

    /// 按用户设置安排本次录像的自动停止任务。
    @MainActor
    private func scheduleAutomaticStopIfNeeded() {
        cancelAutomaticStop()
        guard appState.automaticStopDuration > 0 else { return }
        let duration = appState.automaticStopDuration
        automaticStopTask = Task {
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            await stopAnyRecording()
        }
    }

    /// 取消仅属于当前录像的自动停止任务。
    @MainActor
    private func cancelAutomaticStop() {
        automaticStopTask?.cancel()
        automaticStopTask = nil
    }

    /// 记录当前时刻在最终成片时间轴中的位置，并同步到恢复清单。
    @MainActor
    private func addRecordingMarker() {
        guard let recordingStartDate, isActivelyRecording else { return }
        let markerOffset = recordingCoordinator.state == .recording
            ? rollingBufferRecorder.currentProtectedTimelineDuration()
            : recordingTimelineOffset + max(0, Date().timeIntervalSince(recordingStartDate))
        let marker = RecordingMarker(
            id: UUID(),
            offset: markerOffset,
            createdAt: Date()
        )
        recordingMarkers.append(marker)
        do {
            try RecordingRecoveryStore.shared.appendMarker(marker)
        } catch {
            diagnosticLogger.record(
                .recordingFailed,
                error: error,
                context: [
                    "operation": "appendRecordingMarker",
                    "mode": recordingCoordinator.state == .recording ? "segmented" : "regular"
                ]
            )
            appState.lastErrorMessage = "录像标记保存失败：\(error.localizedDescription)"
        }
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
    }

    private func configureCameraIfNeeded(generation: Int) async {
        guard !isConfiguring else { return }
        guard isCameraLifecycleCurrent(generation) else { return }
        isConfiguring = true
        appState.recordingState = .requestingPermission

        cameraController.sampleBufferHandler = { sampleBuffer, mediaType in
            rollingBufferRecorder.append(sampleBuffer, mediaType: mediaType)
            if mediaType == .audio {
                speechCommandRecognizer.appendAudioSampleBuffer(sampleBuffer)
                VoiceprintAudioBuffer.shared.append(sampleBuffer)
            }
        }
        rollingBufferRecorder.snapshotHandler = { snapshot in
            Task { @MainActor in
                rollingBufferSnapshot = snapshot
                updateRecordingEstimate()
                guard recordingCoordinator.state != .recording,
                      appState.recordingState != .finishing,
                      appState.recordingState != .exporting else { return }
                if appState.selectedPreRecordDuration > 0, snapshot.isRunning {
                    appState.recordingState = snapshot.isReady ? .bufferReady : .buffering
                }
            }
        }
        rollingBufferRecorder.protectedSegmentHandler = { segment in
            do {
                try RecordingRecoveryStore.shared.append(segment)
            } catch {
                diagnosticLogger.record(
                    .recordingFailed,
                    error: error,
                    context: [
                        "operation": "appendRecoverySegment",
                        "fileName": segment.url.lastPathComponent,
                        "mode": "segmented"
                    ]
                )
                Task { @MainActor in
                    appState.lastErrorMessage = "录像恢复清单更新失败：\(error.localizedDescription)"
                }
            }
        }
        cameraController.recordingStartedHandler = { _ in
            guard appState.recordingState == .recording else { return }
            recordingStartDate = Date()
            playRecordingStartFeedback()
            scheduleAutomaticStopIfNeeded()
        }
        cameraController.recordingFinishedHandler = { result in
            switch result {
            case .success(let url):
                Task { await saveRegularRecording(from: url) }
            case .failure(let error):
                cancelAutomaticStop()
                recordingStartDate = nil
                if regularRecoveryRegistered {
                    presentRecoveryFailure(error)
                } else {
                    appState.recordingState = .failed
                    appState.lastErrorMessage = error.localizedDescription
                }
            }
        }
        cameraController.sessionInterruptedHandler = { message in
            Task { await handleSessionInterruption(message: message) }
        }
        cameraController.sessionResumedHandler = {
            Task { await handleSessionResumed() }
        }
        cameraController.sessionRuntimeErrorHandler = { message in
            Task { await handleSessionInterruption(message: message) }
        }

        speechCommandRecognizer.onStartCommand = {
            guard appState.isVoiceControlEnabled, scenePhase == .active else { return }
            guard !isActivelyRecording else { return }
            Task { await handleVoiceStartCommand() }
        }
        speechCommandRecognizer.onStopCommand = {
            guard appState.isVoiceControlEnabled, scenePhase == .active else { return }
            guard isActivelyRecording else { return }
            Task { await handleVoiceStopCommand() }
        }

        var configurationStep = "requestCameraAndMicrophone"
        do {
            try await permissionCoordinator.requestCameraAndMicrophone()
            guard isCameraLifecycleCurrent(generation) else {
                isConfiguring = false
                return
            }
            appState.recordingState = .configuring
            configurationStep = "validateFrameRate"
            guard CameraCapabilityProvider().supportedFrameRates(
                for: appState.selectedVideoQuality,
                lensMode: selectedLensMode
            ).contains(appState.selectedFrameRate) else {
                throw CameraSessionError.unsupportedFrameRate(
                    appState.selectedFrameRate,
                    appState.selectedVideoQuality.title
                )
            }
            configurationStep = "configureSession"
            try await cameraController.configure(configuration: makeCameraConfiguration())
            guard isCameraLifecycleCurrent(generation) else {
                cameraController.stopSession()
                isConfiguring = false
                return
            }
            cameraController.startSession()
            startPreRecordingIfNeeded()
            appState.recordingState = appState.selectedPreRecordDuration > 0 ? .buffering : .idle
            appState.lastErrorMessage = nil
            if appState.isVoiceControlEnabled {
                await startVoiceRecognition()
                Task { await voiceprintService.prepareForVerification() }
            }
        } catch {
            if configurationStep == "requestCameraAndMicrophone" {
                let reasonCode: String
                switch error as? PermissionError {
                case .cameraDenied: reasonCode = "camera"
                case .microphoneDenied: reasonCode = "microphone"
                case .speechDenied: reasonCode = "speech"
                case .photoLibraryDenied: reasonCode = "photoLibrary"
                case nil: reasonCode = "unknown"
                }
                diagnosticLogger.record(
                    .cameraPermissionDenied,
                    error: error,
                    context: [
                        "operation": configurationStep,
                        "reasonCode": reasonCode
                    ]
                )
            } else if configurationStep == "validateFrameRate" {
                diagnosticLogger.record(
                    .cameraOperationFailed,
                    error: error,
                    context: [
                        "operation": configurationStep,
                        "mode": selectedLensMode.rawValue,
                        "quality": appState.selectedVideoQuality.resolution,
                        "frameRate": String(appState.selectedFrameRate)
                    ]
                )
            }
            if isCameraLifecycleCurrent(generation) {
                appState.recordingState = .failed
                appState.lastErrorMessage = error.localizedDescription
            }
        }

        isConfiguring = false
        if isCameraLifecycleCurrent(generation), pendingCaptureOrientation != nil {
            await applyPendingCaptureOrientationIfNeeded()
        }
    }

    /// 按设置启动本地声音识别，并向用户显示启动失败原因。
    private func startVoiceRecognition() async {
        guard appState.isVoiceControlEnabled,
              scenePhase == .active,
              selectedSection == .camera,
              !speechCommandRecognizer.isListening else { return }
        var operation = "requestSpeechPermission"
        do {
            try await permissionCoordinator.requestSpeechRecognition()
            operation = "startSpeechRecognition"
            try speechCommandRecognizer.start(configuration: makeVoiceCommandConfiguration())
        } catch {
            if operation == "requestSpeechPermission" {
                diagnosticLogger.record(
                    .speechOperationFailed,
                    error: error,
                    context: [
                        "operation": operation,
                        "reasonCode": "speechPermission"
                    ]
                )
            }
            appState.lastErrorMessage = error.localizedDescription
        }
    }

    private func makeCameraConfiguration() -> CameraConfiguration {
        var configuration = CameraConfiguration()
        configuration.videoQuality = appState.selectedVideoQuality
        configuration.frameRate = Int32(appState.selectedFrameRate)
        configuration.isStabilizationEnabled = appState.isStabilizationEnabled
        configuration.lensMode = selectedLensMode
        return configuration
    }

    private func makeVoiceCommandConfiguration() -> VoiceCommandConfiguration {
        let startPhrase = appState.voiceStartPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let stopPhrase = appState.voiceStopPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        return VoiceCommandConfiguration(
            startPhrase: startPhrase.isEmpty ? "相机开始拍摄" : startPhrase,
            stopPhrase: stopPhrase.isEmpty ? "拍摄结束收工" : stopPhrase
        )
    }

    /// 通过声纹校验后执行语音开始命令。
    private func handleVoiceStartCommand() async {
        guard await authorizeVoiceCommand() else { return }
        guard !isActivelyRecording else { return }
        await startAnyRecording()
    }

    /// 通过声纹校验后执行语音停止命令。
    private func handleVoiceStopCommand() async {
        guard await authorizeVoiceCommand() else { return }
        guard isActivelyRecording else { return }
        await stopAnyRecording()
    }

    /// 验证最近说出口令的人是否与本机声纹匹配。
    private func authorizeVoiceCommand() async -> Bool {
        let result = await voiceprintService.verifyRecentCommand()
        switch result {
        case .notRequired, .accepted:
            return true
        case .rejected:
            appState.lastErrorMessage = "未匹配到本机用户，已忽略语音命令。"
            return false
        case .unavailable(let message):
            appState.lastErrorMessage = message
            return false
        }
    }

    @MainActor
    private func switchLensMode() async {
        guard !isSwitchingLens else { return }
        guard !isActivelyRecording else {
            appState.lastErrorMessage = "录制或预录制缓存进行中，无法切换镜头。"
            return
        }
        isSwitchingLens = true
        defer { isSwitchingLens = false }

        let modes = CameraLensMode.allCases
        let currentIndex = modes.firstIndex(of: selectedLensMode) ?? 0
        let nextLensMode = modes[(currentIndex + 1) % modes.count]
        let supportedFrameRates = CameraCapabilityProvider().supportedFrameRates(
            for: appState.selectedVideoQuality,
            lensMode: nextLensMode
        )
        guard supportedFrameRates.contains(appState.selectedFrameRate) else {
            let error: CameraSessionError = supportedFrameRates.isEmpty
                ? .deviceUnavailable
                : .unsupportedFrameRate(
                    appState.selectedFrameRate,
                    appState.selectedVideoQuality.title
                )
            diagnosticLogger.record(
                .cameraOperationFailed,
                error: error,
                context: [
                    "operation": "validateLensSwitch",
                    "mode": nextLensMode.rawValue,
                    "quality": appState.selectedVideoQuality.resolution,
                    "frameRate": String(appState.selectedFrameRate)
                ]
            )
            appState.lastErrorMessage = supportedFrameRates.isEmpty
                ? "当前设备没有可用的超广角镜头。"
                : "目标镜头不支持当前清晰度和帧率。"
            return
        }
        let previousLensMode = selectedLensMode
        selectedLensMode = nextLensMode

        do {
            appState.recordingState = .configuring
            cameraController.stopSession()
            rollingBufferRecorder.clear()
            isRollingBufferEnabled = false
            try await cameraController.configure(configuration: makeCameraConfiguration())
            cameraController.startSession()
            startPreRecordingIfNeeded()
            isTorchEnabled = false
            appState.recordingState = .idle
            appState.lastErrorMessage = nil
            if captureOrientation != deviceOrientation {
                await requestCaptureOrientation(deviceOrientation)
            }
        } catch {
            selectedLensMode = previousLensMode
            appState.recordingState = .failed
            appState.lastErrorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func applyPowerSavingSideEffects(isEnabled: Bool) {
        if isEnabled {
            if brightnessBeforePowerSaving == nil {
                brightnessBeforePowerSaving = UIScreen.main.brightness
            }
            UIScreen.main.brightness = 0.05
            UIApplication.shared.isIdleTimerDisabled = true
        } else {
            restorePowerSavingSideEffects()
        }
    }

    @MainActor
    private func restorePowerSavingSideEffects() {
        if let brightnessBeforePowerSaving {
            UIScreen.main.brightness = brightnessBeforePowerSaving
            self.brightnessBeforePowerSaving = nil
        }
        UIApplication.shared.isIdleTimerDisabled = false
    }

    @MainActor
    private func saveRegularRecording(from temporaryURL: URL) async {
        var operation = "loadRegularRecovery"
        var diagnosticRecordingID: UUID?
        var diagnosticFileName: String?
        do {
            let recoveryManifest = try RecordingRecoveryStore.shared.load()
            let recordingID: UUID
            if let recoveryManifest, recoveryManifest.mode == .regular {
                recordingID = recoveryManifest.id
            } else {
                recordingID = UUID()
            }
            diagnosticRecordingID = recordingID
            let destinationURL = appState.recordingRepository.videoDirectory
                .appendingPathComponent(recordingID.uuidString)
                .appendingPathExtension("mov")
            diagnosticFileName = destinationURL.lastPathComponent
            operation = "moveRegularRecording"
            if !FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.moveItem(at: temporaryURL, to: destinationURL)
            }
            if appState.recordingRepository.recording(fileName: destinationURL.lastPathComponent) != nil {
                if temporaryURL != destinationURL,
                   FileManager.default.fileExists(atPath: temporaryURL.path) {
                    try? FileManager.default.removeItem(at: temporaryURL)
                }
            } else {
                operation = "inspectRegularRecording"
                let duration = try await videoDuration(for: destinationURL)
                operation = "makeRegularMetadata"
                var metadata = try appState.recordingRepository.makeMetadata(
                    for: destinationURL,
                    preRecordDuration: 0,
                    resolution: appState.selectedVideoQuality.resolution,
                    fps: appState.selectedFrameRate,
                    cameraPosition: "back",
                    duration: duration,
                    markers: recordingMarkers
                )
                if let recoveryManifest {
                    metadata.createdAt = recoveryManifest.createdAt
                }
                operation = "addRegularMetadata"
                try appState.recordingRepository.add(metadata)
            }
            operation = "completeRegularRecovery"
            if regularRecoveryRegistered {
                try RecordingRecoveryStore.shared.complete()
                regularRecoveryRegistered = false
            }
            appState.recordingState = .idle
            appState.lastErrorMessage = nil
            recordingMarkers.removeAll()
            if canRestartCaptureAfterSaving, captureOrientation != deviceOrientation {
                await requestCaptureOrientation(deviceOrientation)
            } else if canRestartCaptureAfterSaving {
                startPreRecordingIfNeeded()
            }
            diagnosticLogger.record(
                .recordingSaved,
                context: [
                    "recordingID": recordingID.uuidString,
                    "fileName": destinationURL.lastPathComponent,
                    "mode": "regular",
                    "quality": appState.selectedVideoQuality.resolution,
                    "frameRate": String(appState.selectedFrameRate)
                ]
            )
        } catch {
            if operation != "makeRegularMetadata", operation != "addRegularMetadata" {
                var context = [
                    "operation": operation,
                    "mode": "regular"
                ]
                if let diagnosticRecordingID {
                    context["recordingID"] = diagnosticRecordingID.uuidString
                }
                if let diagnosticFileName {
                    context["fileName"] = diagnosticFileName
                }
                diagnosticLogger.record(.recordingFailed, error: error, context: context)
            }
            presentRecoveryFailure(error)
        }
    }

    private func startPreRecordingIfNeeded() {
        guard scenePhase == .active,
              selectedSection == .camera,
              !isSessionInterrupted,
              !isRecoveryPending else { return }
        guard appState.selectedPreRecordDuration > 0 else {
            rollingBufferRecorder.updatePreRecordDuration(0)
            rollingBufferRecorder.clear()
            isRollingBufferEnabled = false
            rollingBufferSnapshot = .empty
            appState.recordingState = .idle
            updateRecordingEstimate()
            return
        }
        guard !isRollingBufferEnabled else {
            rollingBufferRecorder.updatePreRecordDuration(appState.selectedPreRecordDuration)
            return
        }
        rollingBufferRecorder.updatePreRecordDuration(appState.selectedPreRecordDuration)
        rollingBufferRecorder.updateFrameRate(appState.selectedFrameRate)
        rollingBufferRecorder.start()
        isRollingBufferEnabled = true
        appState.recordingState = .buffering
        updateRecordingEstimate()
    }

    /// 跟随设备物理方向更新预览；正式录像期间冻结文件方向。
    @MainActor
    private func handleDeviceOrientationChange() async {
        guard let newOrientation = currentDeviceCameraOrientation,
              newOrientation != deviceOrientation else { return }
        deviceOrientation = newOrientation
        levelMonitor.updateOrientation(newOrientation)

        guard recordingCoordinator.state != .recording,
              !cameraController.isRecording,
              !regularRecoveryRegistered,
              !isExporting else { return }
        await requestCaptureOrientation(newOrientation)
    }

    /// 记录最新方向目标；当前重配完成后会继续应用期间收到的新方向。
    @MainActor
    private func requestCaptureOrientation(_ orientation: CameraOrientation) async {
        pendingCaptureOrientation = orientation
        await applyPendingCaptureOrientationIfNeeded()
    }

    /// 串行更新捕获角度并重建预录缓存，不停止相机会话，避免转屏时预览闪黑。
    @MainActor
    private func applyPendingCaptureOrientationIfNeeded() async {
        guard !isConfiguring else { return }
        while let targetOrientation = pendingCaptureOrientation {
            pendingCaptureOrientation = nil
            guard targetOrientation != captureOrientation else { continue }
            guard canRestartCaptureAfterSaving,
                  !isActivelyRecording,
                  !isExporting else {
                pendingCaptureOrientation = targetOrientation
                return
            }

            let previousOrientation = captureOrientation
            captureOrientation = targetOrientation
            isConfiguring = true
            do {
                rollingBufferRecorder.clear()
                isRollingBufferEnabled = false
                rollingBufferSnapshot = .empty
                try await cameraController.updateCaptureRotation()
                guard canRestartCaptureAfterSaving else {
                    captureOrientation = previousOrientation
                    isConfiguring = false
                    return
                }
                startPreRecordingIfNeeded()
                appState.lastErrorMessage = nil
            } catch {
                captureOrientation = previousOrientation
                pendingCaptureOrientation = nil
                appState.recordingState = .failed
                appState.lastErrorMessage = error.localizedDescription
            }
            isConfiguring = false
        }
    }

    /// 更新基于实际片段码率的保守剩余录像时长。
    @MainActor
    private func updateRecordingEstimate() {
        deviceHealthMonitor.updateRecordingEstimate(
            measuredBytesPerSecond: rollingBufferSnapshot.bytesPerSecond,
            quality: appState.selectedVideoQuality,
            isPreRecordEnabled: appState.selectedPreRecordDuration > 0
        )
    }

    /// 存储空间进入严重状态时停止新增数据，并优先完成当前录像保存。
    @MainActor
    private func handleCriticalStorage() async {
        appState.lastErrorMessage = "存储空间严重不足，正在保护当前录像。"
        if isActivelyRecording || recordingCoordinator.state == .recording {
            await stopAnyRecording()
        } else if isRollingBufferEnabled {
            rollingBufferRecorder.stop()
            isRollingBufferEnabled = false
            appState.recordingState = .failed
        }
    }

    /// 启动相机前自动恢复上次已经完整落盘的录像内容。
    @MainActor
    private func recoverInterruptedRecordingIfNeeded() async {
        guard !isExporting else { return }
        isExporting = true
        defer { isExporting = false }
        do {
            if let recovery = try await recordingCoordinator.recoverInterruptedRecording(
                repository: appState.recordingRepository
            ) {
                let metadata = recovery.metadata
                regularRecoveryRegistered = false
                isRecoveryPending = false
                recordingMarkers.removeAll()
                appState.recordingState = .idle
                if recovery.repairedManifest, recovery.discardedTrailingSegmentCount > 0 {
                    appState.lastErrorMessage = "已修复恢复信息、恢复完整片段，并舍弃 \(recovery.discardedTrailingSegmentCount) 个未完成的末尾片段：\(metadata.fileName)"
                } else if recovery.repairedManifest {
                    appState.lastErrorMessage = "已修复恢复信息并恢复录像：\(metadata.fileName)"
                } else if recovery.discardedTrailingSegmentCount > 0 {
                    appState.lastErrorMessage = "已恢复异常中断的录像，并舍弃 \(recovery.discardedTrailingSegmentCount) 个未完成的末尾片段：\(metadata.fileName)"
                } else {
                    appState.lastErrorMessage = "已恢复异常中断的录像：\(metadata.fileName)"
                }
                rollingBufferRecorder.clear(force: true)
                rollingBufferSnapshot = .empty
                isRollingBufferEnabled = false
                if cameraController.session.isRunning {
                    startPreRecordingIfNeeded()
                }
            }
        } catch {
            isRecoveryPending = true
            recoveryErrorMessage = "已保留可恢复文件。\n\(error.localizedDescription)"
            isRecoveryAlertPresented = true
        }
    }

    /// 按用户确认删除无法恢复的清单和残留文件。
    @MainActor
    private func discardPendingRecovery() {
        do {
            try RecordingRecoveryStore.shared.discardPendingRecovery()
            regularRecoveryRegistered = false
            isRecoveryPending = false
            recordingMarkers.removeAll()
            recordingCoordinator.transition(to: .idle)
            appState.recordingState = .idle
            appState.lastErrorMessage = "已删除异常录像残留。"
            rollingBufferRecorder.clear(force: true)
            rollingBufferSnapshot = .empty
            isRollingBufferEnabled = false
            if cameraController.session.isRunning {
                startPreRecordingIfNeeded()
            }
        } catch {
            diagnosticLogger.record(
                .recoveryFailed,
                error: error,
                context: ["operation": "discardPendingRecovery"]
            )
            appState.lastErrorMessage = error.localizedDescription
        }
    }

    private func videoDuration(for url: URL) async throws -> TimeInterval {
        let asset = AVURLAsset(url: url)
        return try await asset.load(.duration).seconds
    }

    /// 保存失败时保留恢复清单，并在当前进程立即提供重试和删除入口。
    @MainActor
    private func presentRecoveryFailure(_ error: Error) {
        presentRecoveryFailureMessage(error.localizedDescription)
    }

    /// 将保存失败切换为明确的待恢复状态。
    @MainActor
    private func presentRecoveryFailureMessage(_ message: String) {
        appState.recordingState = .failed
        appState.lastErrorMessage = message
        isRecoveryPending = true
        recoveryErrorMessage = "已保留可恢复文件。\n\(message)"
        isRecoveryAlertPresented = true
    }

    private func playRecordingStartFeedback() {
        AudioServicesPlaySystemSound(1117)
        playStrongRecordingVibration()
    }

    private func playRecordingStopFeedback() {
        AudioServicesPlaySystemSound(1118)
        playStrongRecordingVibration()
    }

    /// 在相机占用麦克风期间播放清晰可感知的系统振动。
    private func playStrongRecordingVibration() {
        try? AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(true)
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        let hapticGenerator = UIImpactFeedbackGenerator(style: .heavy)
        hapticGenerator.prepare()
        hapticGenerator.impactOccurred(intensity: 1)
    }
}

private struct FocusIndicatorView: View {
    let isLocked: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .stroke(isLocked ? .orange : .yellow, lineWidth: 2)
            .frame(width: 72, height: 72)
            .overlay(alignment: .top) {
                if isLocked {
                    Text("AE/AF LOCK")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(.orange)
                        .offset(y: -17)
                }
            }
    }
}

private struct LevelOverlayView: View {
    let angleDegrees: Double
    let isLevel: Bool

    var body: some View {
        VStack {
            Spacer()
            ZStack {
                Capsule()
                    .fill(.black.opacity(0.42))
                    .frame(width: 132, height: 34)

                Capsule()
                    .fill(isLevel ? Color(red: 0.36, green: 0.85, blue: 0.78) : .white)
                    .frame(width: 92, height: 3)
                    .rotationEffect(.degrees(angleDegrees))

                Circle()
                    .fill(isLevel ? Color(red: 0.36, green: 0.85, blue: 0.78) : .white)
                    .frame(width: 8, height: 8)
            }
            Spacer()
        }
    }
}

private struct GridOverlayView: View {
    var body: some View {
        GeometryReader { proxy in
            Path { path in
                let thirdWidth = proxy.size.width / 3
                let thirdHeight = proxy.size.height / 3

                for index in 1...2 {
                    let x = thirdWidth * CGFloat(index)
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: proxy.size.height))

                    let y = thirdHeight * CGFloat(index)
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: proxy.size.width, y: y))
                }
            }
            .stroke(.white.opacity(0.45), lineWidth: 1)
        }
    }
}

private struct PowerSavingView: View {
    let isRecording: Bool
    let remainingDuration: TimeInterval?
    let warning: DeviceHealthWarning?
    let exit: () -> Void
    let stopRecording: () -> Void

    var body: some View {
        ZStack {
            Color.black
            VStack(spacing: 24) {
                Text(isRecording ? "录制中" : "省电模式")
                    .font(.title.bold())
                    .foregroundStyle(.white)

                Text("保持 App 前台运行。按电源键锁屏可能中断录像。")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.65))
                    .multilineTextAlignment(.center)

                if let remainingDuration {
                    Text("约可继续录制 \(formatRemainingDuration(remainingDuration))")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                }

                if let warning {
                    Label(warning.message, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.yellow)
                        .multilineTextAlignment(.center)
                }

                HStack {
                    Button("退出省电", action: exit)
                    if isRecording {
                        Button("停止录制", role: .destructive, action: stopRecording)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
        }
    }

    private func formatRemainingDuration(_ duration: TimeInterval) -> String {
        let totalMinutes = max(0, Int(duration) / 60)
        return String(format: "%02d:%02d", totalMinutes / 60, totalMinutes % 60)
    }
}

#Preview {
    let appState = AppState()
    CameraView(
        selectedSection: .constant(.camera),
        selectedLensMode: .constant(.wide)
    )
        .environmentObject(appState)
        .environmentObject(appState.powerMonitor)
}
