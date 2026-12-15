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
    @State private var lastPreviewSize: CGSize = .zero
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
    @State private var lastControlsUnlockDate: Date = .distantPast
    @State private var markerToastMessage: String?

    private let permissionCoordinator = PermissionCoordinator()
    private let storageMonitor = StorageMonitor()
    private let diagnosticLogger = DiagnosticLogger.shared

    private let camBgDark = Color(red: 0.027, green: 0.051, blue: 0.071)
    private let camBgDeep = Color(red: 0.020, green: 0.035, blue: 0.051)
    private let camSurface1 = Color(red: 0.055, green: 0.090, blue: 0.122)
    private let camSurface2 = Color(red: 0.082, green: 0.133, blue: 0.176)
    private let camMint = Color(red: 0.306, green: 0.878, blue: 0.776)
    private let camAmber = Color(red: 0.961, green: 0.651, blue: 0.137)
    private let camRed = Color(red: 1.0, green: 0.271, blue: 0.227)

    var body: some View {
        GeometryReader { proxy in
            let topSafeArea = currentWindowSafeAreaInsets.top
            let bottomSafeArea = currentWindowSafeAreaInsets.bottom
            let bottomControlPadding = max(16, bottomSafeArea + 6)
            let controlsHeight: CGFloat = 148 + bottomControlPadding
            let previewHeight = max(0, proxy.size.height - controlsHeight)

            ZStack(alignment: .top) {
                Color(red: 0.016, green: 0.031, blue: 0.043).ignoresSafeArea()

                if isPowerSaving {
                    PowerSavingView(
                        isRecording: recordingCoordinator.state == .recording || cameraController.isRecording,
                        recordingStartDate: recordingStartDate,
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
                            if cameraController.isFocusExposureLocked {
                                showTransientCameraToast("已锁定，再次点击准星图标可解锁")
                                return
                            }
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
                        .onAppear {
                            lastPreviewSize = CGSize(width: proxy.size.width, height: previewHeight)
                        }
                        .onChange(of: proxy.size) { _, newSize in
                            lastPreviewSize = CGSize(width: newSize.width, height: max(0, newSize.height - controlsHeight))
                        }

                    // 上下轻暗角，保证极简悬浮 HUD 在任意光照下清晰可读
                    LinearGradient(
                        stops: [
                            .init(color: Color(red: 0.016, green: 0.039, blue: 0.055).opacity(0.68), location: 0),
                            .init(color: .clear, location: 0.24),
                            .init(color: .clear, location: 0.78),
                            .init(color: Color(red: 0.016, green: 0.039, blue: 0.055).opacity(0.80), location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(width: proxy.size.width, height: previewHeight)
                    .allowsHitTesting(false)

                    if appState.isGridEnabled {
                        GridOverlayView()
                            .frame(width: proxy.size.width, height: previewHeight)
                            .allowsHitTesting(false)
                    }

                    if let focusIndicatorPoint {
                        FocusIndicatorView(
                            isLocked: cameraController.isFocusExposureLocked,
                            lockBadgeTitle: cameraController.isFocusHardwareLocked ? "AE/AF LOCK" : "AE LOCK"
                        )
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
                            .padding(.top, topSafeArea + 4)
                        Spacer()
                    }
                    .frame(width: proxy.size.width, height: previewHeight)
                }

                if !isPowerSaving {
                    bottomBar(bottomPadding: bottomControlPadding)
                        .frame(width: proxy.size.width, height: controlsHeight)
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
            if isEnabled, isAppForegroundActive, selectedSection == .camera {
                Task { await startVoiceRecognition() }
            } else {
                speechCommandRecognizer.stop()
                voiceprintService.setCommandListening(false)
            }
        }
        .onChange(of: scenePhase) { _, newValue in
            if newValue == .background {
                let generation = advanceCameraLifecycleGeneration()
                _ = enqueueLifecycleOperation(
                    generation: generation,
                    requiresCurrentGeneration: false
                ) {
                    await handleAppDidEnterBackground()
                }
            } else if newValue == .active {
                ensureCameraStartedIfNeeded()
            } else {
                // 瞬时 inactive（冷启动过渡、通知横幅等）只暂停语音监听，不推进代次中断正在进行的相机启动。
                speechCommandRecognizer.stop()
                voiceprintService.setCommandListening(false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            ensureCameraStartedIfNeeded()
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

    /// 顶部极简静速 HUD：无双层 TabBar，仅保留画质胶囊、居中录制计时/可录时长与右上设置入口。
    private var topBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("\(appState.selectedVideoQuality.title) · \(appState.selectedFrameRate)")
                    .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Color(red: 0.031, green: 0.063, blue: 0.086).opacity(0.66), in: Capsule())
                    .overlay {
                        Capsule().stroke(.white.opacity(0.14), lineWidth: 1)
                    }

                Spacer(minLength: 4)

                if let recordingStartDate {
                    TimelineView(.periodic(from: recordingStartDate, by: 1)) { context in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(.white)
                                .frame(width: 6, height: 6)
                            Text(formattedRecordingDuration(from: recordingStartDate, to: context.date))
                                .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6)
                        .background(camRed.opacity(0.92), in: Capsule())
                        .overlay {
                            Capsule().stroke(.white.opacity(0.22), lineWidth: 1)
                        }
                    }
                } else if let remainingDuration = deviceHealthMonitor.estimatedRemainingDuration {
                    Text("约可录 \(formattedRemainingDuration(remainingDuration))")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.82))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color(red: 0.031, green: 0.063, blue: 0.086).opacity(0.66), in: Capsule())
                        .overlay {
                            Capsule().stroke(.white.opacity(0.12), lineWidth: 1)
                        }
                }

                Spacer(minLength: 4)

                Button {
                    selectedSection = .settings
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Color(red: 0.031, green: 0.063, blue: 0.086).opacity(0.66), in: Circle())
                        .overlay {
                            Circle().stroke(.white.opacity(0.14), lineWidth: 1)
                        }
                }
                .buttonStyle(.plain)
                .disabled(isRecordingConfigurationLocked || isControlsLocked)
                .opacity((isRecordingConfigurationLocked || isControlsLocked) ? 0.42 : 1)
                .accessibilityLabel("设置")
            }

            if appState.selectedPreRecordDuration > 0 || appState.isVoiceControlEnabled || cameraController.isFocusExposureLocked {
                HStack(spacing: 8) {
                    if cameraController.isFocusExposureLocked {
                        HStack(spacing: 4) {
                            Image(systemName: "scope")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(camAmber)
                            Text(cameraController.isFocusHardwareLocked ? "AE/AF 已锁定" : "AE 已锁定")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(camAmber)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(camAmber.opacity(0.18), in: Capsule())
                        .overlay {
                            Capsule().stroke(camAmber.opacity(0.45), lineWidth: 1)
                        }
                    }

                    if appState.selectedPreRecordDuration > 0 {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(rollingBufferSnapshot.isReady ? camMint : camAmber)
                                .frame(width: 6, height: 6)
                            Text(
                                rollingBufferSnapshot.isReady
                                    ? "预录 \(compactPreRecordDuration(appState.selectedPreRecordDuration)) 就绪"
                                    : "预录缓存建立中"
                            )
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.9))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color(red: 0.031, green: 0.063, blue: 0.086).opacity(0.60), in: Capsule())
                    }

                    if appState.isVoiceControlEnabled {
                        HStack(spacing: 4) {
                            Image(systemName: "mic.fill")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(camMint)
                            Text(compactVoiceStatus)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.9))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color(red: 0.031, green: 0.063, blue: 0.086).opacity(0.60), in: Capsule())
                    }
                }
            }

            if let warning = deviceHealthMonitor.highestPriorityWarning {
                Label(warning.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(red: 1.0, green: 0.816, blue: 0.478))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(camAmber.opacity(0.22), in: Capsule())
                    .overlay {
                        Capsule().stroke(camAmber.opacity(0.45), lineWidth: 1)
                    }
            }
        }
        .padding(.horizontal, 14)
    }

    private var compactVoiceStatus: String {
        if voiceprintService.isVerifying {
            return "声纹验证中…"
        }
        if !speechCommandRecognizer.isListening {
            return speechCommandRecognizer.lastErrorDescription != nil ? "语音异常" : "语音未启动"
        }
        if let transcription = speechCommandRecognizer.lastTranscription,
           !transcription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return transcription
        }
        return voiceprintService.isEnabled ? "语音 · 声纹" : "语音待命"
    }

    /// 底部低重心专业控制坞：焦段胶囊 + 快捷圆钮 + 媒体库缩略图/快门/预录圆盘或打点按钮。
    private func bottomBar(bottomPadding: CGFloat) -> some View {
        let validRecordingCount = appState.recordingRepository.recordings.count
        let latestThumbURL = appState.recordingRepository.recordings.first?.thumbnailURL

        return VStack(spacing: 16) {
            // 第一行：左侧焦段切换胶囊 + 右侧四个辅助圆钮
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    ForEach([CameraLensMode.ultraWide, CameraLensMode.wide], id: \.rawValue) { mode in
                        let isActive = selectedLensMode == mode
                        Button {
                            Task { await selectLensMode(mode) }
                        } label: {
                            Text(mode == .ultraWide ? "0.5×" : "1×")
                                .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                                .foregroundStyle(isActive ? camMint : .white.opacity(0.58))
                                .frame(minWidth: 38, minHeight: 28)
                                .padding(.horizontal, 6)
                                .background {
                                    if isActive {
                                        Capsule()
                                            .fill(camSurface2)
                                            .overlay {
                                                Capsule().stroke(camMint.opacity(0.42), lineWidth: 1)
                                            }
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .disabled(isControlsLocked || isRecordingConfigurationLocked || isSwitchingLens)
                        .accessibilityLabel(mode.title)
                    }
                }
                .padding(3)
                .background(camSurface1, in: Capsule())
                .overlay {
                    Capsule().stroke(.white.opacity(0.09), lineWidth: 1)
                }
                .opacity((isControlsLocked || isRecordingConfigurationLocked) ? 0.42 : 1)

                Spacer()

                HStack(spacing: 8) {
                    Group {
                        Button {
                            Task { await toggleTorch() }
                        } label: {
                            cameraQuickCircle(
                                systemImage: isTorchEnabled ? "flashlight.on.fill" : "flashlight.off.fill",
                                isHighlighted: isTorchEnabled
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isTorchEnabled ? "关闭补光" : "开启补光")

                        Button {
                            Task { await toggleFocusExposureLock() }
                        } label: {
                            cameraQuickCircle(
                                systemImage: "scope",
                                isHighlighted: cameraController.isFocusExposureLocked
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(cameraController.isFocusExposureLocked ? "解除对焦曝光锁定" : "锁定对焦曝光")

                        Button {
                            isPowerSaving = true
                        } label: {
                            cameraQuickCircle(systemImage: "moon.fill", isHighlighted: false)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("省电模式")
                    }
                    .disabled(isControlsLocked)
                    .opacity(isControlsLocked ? 0.42 : 1)

                    cameraQuickCircle(
                        systemImage: isControlsLocked ? "lock.fill" : "lock.open.fill",
                        isHighlighted: isControlsLocked
                    )
                    .contentShape(Circle())
                    .onTapGesture {
                        if isControlsLocked {
                            showTransientCameraToast("长按锁图标解除操作锁")
                            return
                        }
                        guard Date().timeIntervalSince(lastControlsUnlockDate) > 0.6 else { return }
                        isControlsLocked = true
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        showTransientCameraToast("已锁定辅助按键，长按锁图标解锁")
                    }
                    .highPriorityGesture(
                        LongPressGesture(minimumDuration: 0.8).onEnded { _ in
                            guard isControlsLocked else { return }
                            lastControlsUnlockDate = Date()
                            isControlsLocked = false
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            showTransientCameraToast("已解除操作锁")
                        }
                    )
                    .accessibilityElement()
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(isControlsLocked ? "长按解除操作锁" : "锁定拍摄辅助按钮")
                }
            }

            // 第二行：三栏对称快门栏（左媒体库缩略图入口 · 中大快门 · 右预录圆盘/精彩标记）
            HStack {
                // 左：媒体库入口 + 视频计数徽标
                HStack {
                    Button {
                        selectedSection = .library
                    } label: {
                        CameraLibraryThumbButton(thumbnailURL: latestThumbURL, count: validRecordingCount, mint: camMint, surface2: camSurface2)
                    }
                    .buttonStyle(.plain)
                    .disabled(isRecordingConfigurationLocked || isControlsLocked)
                    .opacity((isRecordingConfigurationLocked || isControlsLocked) ? 0.42 : 1)
                    .accessibilityLabel("打开媒体库")
                    Spacer()
                }

                // 中：静速大快门（录制时平滑变形为圆角方块）
                Button {
                    Task { await toggleRecording() }
                } label: {
                    ZStack {
                        Circle()
                            .stroke(.white.opacity(0.92), lineWidth: 3.5)
                            .frame(width: 74, height: 74)

                        RoundedRectangle(cornerRadius: isActivelyRecording ? 7 : 30, style: .continuous)
                            .fill(camRed)
                            .frame(
                                width: isActivelyRecording ? 26 : 58,
                                height: isActivelyRecording ? 26 : 58
                            )
                            .animation(.spring(response: 0.24, dampingFraction: 0.78), value: isActivelyRecording)
                    }
                }
                .buttonStyle(.plain)
                .disabled(isExporting)
                .opacity(isExporting ? 0.55 : 1)
                .accessibilityLabel(isActivelyRecording ? "停止录制" : "开始录制")

                // 右：录制中为精彩标记触发器；空闲时为预录时长圆盘
                HStack {
                    Spacer()
                    if isActivelyRecording {
                        Button(action: addRecordingMarker) {
                            HStack(spacing: 6) {
                                Image(systemName: "bookmark.fill")
                                    .font(.system(size: 14, weight: .bold))
                                Text("\(recordingMarkers.count)")
                                    .font(.system(size: 13.5, weight: .heavy).monospacedDigit())
                            }
                            .foregroundStyle(camMint)
                            .frame(height: 52)
                            .padding(.horizontal, 14)
                            .background(camMint.opacity(0.14), in: Capsule())
                            .overlay {
                                Capsule().stroke(camMint.opacity(0.45), lineWidth: 1)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("标记当前时刻")
                    } else {
                        let preEnabled = appState.selectedPreRecordDuration > 0
                        let dialColor: Color = !preEnabled
                            ? .white.opacity(0.55)
                            : (rollingBufferSnapshot.isReady ? camMint : camAmber)
                        Button {
                            guard !isRecordingConfigurationLocked else {
                                appState.lastErrorMessage = "录像保存完成前不能修改预录制时长。"
                                return
                            }
                            isPreRecordDurationPickerPresented = true
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(camSurface1)
                                    .frame(width: 52, height: 52)
                                Circle()
                                    .stroke(
                                        preEnabled ? dialColor.opacity(0.28) : .white.opacity(0.16),
                                        lineWidth: 2
                                    )
                                    .frame(width: 52, height: 52)
                                if preEnabled {
                                    Circle()
                                        .trim(from: 0, to: max(0.08, rollingBufferSnapshot.progress))
                                        .stroke(dialColor, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                                        .rotationEffect(.degrees(-90))
                                        .frame(width: 52, height: 52)
                                }
                                VStack(spacing: 1) {
                                    Image(systemName: "arrow.counterclockwise")
                                        .font(.system(size: 13, weight: .bold))
                                    Text(preEnabled ? compactPreRecordDuration(appState.selectedPreRecordDuration) : "关闭")
                                        .font(.system(size: 10, weight: .heavy).monospacedDigit())
                                }
                                .foregroundStyle(dialColor)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(isControlsLocked || isRecordingConfigurationLocked)
                        .opacity((isControlsLocked || isRecordingConfigurationLocked) ? 0.42 : 1)
                        .accessibilityLabel(preEnabled ? "预录制已开启，点击设置时长" : "预录制已关闭，点击设置时长")
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, bottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            LinearGradient(colors: [camBgDark, camBgDeep], startPoint: .top, endPoint: .bottom)
        )
        .overlay(alignment: .top) {
            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(height: 1)
        }
        .overlay(alignment: .top) {
            floatingCameraToast
                .offset(y: -44)
        }
    }

    @ViewBuilder
    private var floatingCameraToast: some View {
        if let error = appState.lastErrorMessage {
            Text(error)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(camRed.opacity(0.88), in: Capsule())
        } else if isExporting {
            Text("正在封装保存视频…")
                .font(.caption.weight(.semibold))
                .foregroundStyle(camMint)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(camSurface1.opacity(0.94), in: Capsule())
                .overlay { Capsule().stroke(camMint.opacity(0.45), lineWidth: 1) }
        } else if let markerToastMessage {
            Text(markerToastMessage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(camMint)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(camSurface1.opacity(0.94), in: Capsule())
                .overlay { Capsule().stroke(camMint.opacity(0.45), lineWidth: 1) }
        }
    }

    private func cameraQuickCircle(systemImage: String, isHighlighted: Bool) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 15.5, weight: .semibold))
            .foregroundStyle(isHighlighted ? camAmber : .white)
            .frame(width: 36, height: 36)
            .background(isHighlighted ? camAmber.opacity(0.16) : camSurface1, in: Circle())
            .overlay {
                Circle()
                    .stroke(isHighlighted ? camAmber.opacity(0.55) : .white.opacity(0.09), lineWidth: 1)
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
        guard isAppForegroundActive else { return }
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
        guard isAppForegroundActive, selectedSection == .camera else { return }
        await startAnyRecording()
    }

    /// 使用音量减键停止录制，仅在相机页前台响应。
    private func stopFromPhysicalButton() async {
        guard isAppForegroundActive, selectedSection == .camera else { return }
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

    /// 统一判断 App 是否处于前台活跃态，兼容冷启动首帧 SwiftUI scenePhase 滞后于 UIApplication 的情况。
    @MainActor
    private var isAppForegroundActive: Bool {
        scenePhase == .active || UIApplication.shared.applicationState == .active
    }

    /// 仅在相机尚未运行且未在配置中时触发启动，若相机已运行则兜底补拉预录制与语音控制。
    @MainActor
    private func ensureCameraStartedIfNeeded() {
        guard selectedSection == .camera else { return }
        guard !isConfiguring else { return }
        if cameraController.session.isRunning {
            if !isActivelyRecording && !isExporting {
                startPreRecordingIfNeeded()
            }
            if appState.isVoiceControlEnabled {
                Task {
                    await startVoiceRecognition()
                    await voiceprintService.prepareForVerification()
                }
            }
            return
        }
        let generation = advanceCameraLifecycleGeneration()
        _ = enqueueLifecycleOperation(
            generation: generation,
            requiresCurrentGeneration: true
        ) {
            await recoverInterruptedRecordingIfNeeded()
            guard isCameraLifecycleCurrent(generation) else { return }
            await configureCameraIfNeeded(generation: generation)
        }
    }

    /// 判断异步启动结果是否仍属于当前可见的前台相机页面。
    @MainActor
    private func isCameraLifecycleCurrent(_ generation: Int) -> Bool {
        !Task.isCancelled
            && cameraLifecycleGeneration == generation
            && selectedSection == .camera
            && isAppForegroundActive
    }

    private var canRestartCaptureAfterSaving: Bool {
        isAppForegroundActive && selectedSection == .camera && !isSessionInterrupted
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
        guard isAppForegroundActive, selectedSection == .camera else { return }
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

    /// 切换当前镜头的 AE/AF 锁定状态，并同步显示常驻锁定框与轻提示。
    @MainActor
    private func toggleFocusExposureLock() async {
        guard !isFocusLockUpdating else { return }
        isFocusLockUpdating = true
        defer { isFocusLockUpdating = false }
        let targetState = !cameraController.isFocusExposureLocked
        do {
            let result = try await cameraController.setFocusExposureLocked(targetState)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if result.isLocked {
                focusRequestID = nil
                if focusIndicatorPoint == nil, lastPreviewSize.width > 0, lastPreviewSize.height > 0 {
                    focusIndicatorPoint = CGPoint(x: lastPreviewSize.width / 2, y: lastPreviewSize.height / 2)
                }
                if result.isFocusLocked {
                    showTransientCameraToast("已锁定对焦与曝光")
                } else {
                    showTransientCameraToast("超广角为定焦镜头，已锁定曝光")
                }
            } else {
                focusIndicatorPoint = nil
                focusRequestID = nil
                showTransientCameraToast(targetState ? "当前镜头不支持锁定" : "已解除对焦曝光锁定")
            }
        } catch {
            appState.lastErrorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func showTransientCameraToast(_ message: String) {
        markerToastMessage = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            if markerToastMessage == message {
                markerToastMessage = nil
            }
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
        let toast = "已打第 \(recordingMarkers.count) 个精彩标记 · \(formattedRecordingDuration(from: recordingStartDate, to: Date()))"
        markerToastMessage = toast
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            if markerToastMessage == toast {
                markerToastMessage = nil
            }
        }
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
            guard appState.isVoiceControlEnabled, isAppForegroundActive else { return }
            guard !isActivelyRecording else { return }
            Task { await handleVoiceStartCommand() }
        }
        speechCommandRecognizer.onStopCommand = {
            guard appState.isVoiceControlEnabled, isAppForegroundActive else { return }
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
            let capabilityProvider = CameraCapabilityProvider()
            if !capabilityProvider.supportedFrameRates(
                for: appState.selectedVideoQuality,
                lensMode: selectedLensMode
            ).contains(appState.selectedFrameRate) {
                if selectedLensMode != .wide,
                   capabilityProvider.supportedFrameRates(
                       for: appState.selectedVideoQuality,
                       lensMode: .wide
                   ).contains(appState.selectedFrameRate) {
                    selectedLensMode = .wide
                } else {
                    throw CameraSessionError.unsupportedFrameRate(
                        appState.selectedFrameRate,
                        appState.selectedVideoQuality.title
                    )
                }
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
              isAppForegroundActive,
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
    private func selectLensMode(_ targetMode: CameraLensMode) async {
        guard targetMode != selectedLensMode else { return }
        guard !isSwitchingLens else { return }
        guard !isActivelyRecording else {
            appState.lastErrorMessage = "录制或预录制缓存进行中，无法切换镜头。"
            return
        }
        isSwitchingLens = true
        defer { isSwitchingLens = false }

        let nextLensMode = targetMode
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
        guard isAppForegroundActive,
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
    var lockBadgeTitle: String = "AE/AF LOCK"

    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .stroke(isLocked ? .orange : .yellow, lineWidth: 2)
            .frame(width: 72, height: 72)
            .overlay(alignment: .top) {
                if isLocked {
                    Text(lockBadgeTitle)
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

private struct CameraLibraryThumbButton: View {
    let thumbnailURL: URL?
    let count: Int
    let mint: Color
    let surface2: Color
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                LinearGradient(
                    colors: [Color(red: 0.106, green: 0.239, blue: 0.251), Color(red: 0.051, green: 0.114, blue: 0.149)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    Image(systemName: "rectangle.stack.fill")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(mint)
                }
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(.white.opacity(0.18), lineWidth: 1.5)
        }
        .overlay(alignment: .topTrailing) {
            if count > 0 {
                Text("\(count)")
                    .font(.system(size: 10, weight: .heavy).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(surface2, in: Capsule())
                    .overlay {
                        Capsule().stroke(.white.opacity(0.18), lineWidth: 1)
                    }
                    .offset(x: 6, y: -6)
            }
        }
        .task(id: thumbnailURL) {
            guard let thumbnailURL else {
                image = nil
                return
            }
            image = await Task.detached(priority: .utility) {
                UIImage(contentsOfFile: thumbnailURL.path)
            }.value
        }
    }
}

private struct PowerSavingView: View {
    let isRecording: Bool
    let recordingStartDate: Date?
    let remainingDuration: TimeInterval?
    let warning: DeviceHealthWarning?
    let exit: () -> Void
    let stopRecording: () -> Void

    private let mint = Color(red: 0.306, green: 0.878, blue: 0.776)
    private let surface1 = Color(red: 0.055, green: 0.090, blue: 0.122)
    private let surface2 = Color(red: 0.082, green: 0.133, blue: 0.176)
    private let red = Color(red: 1.0, green: 0.271, blue: 0.227)

    var body: some View {
        ZStack {
            Color(red: 0.008, green: 0.016, blue: 0.024)
            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(surface1)
                        .frame(width: 64, height: 64)
                    Circle()
                        .stroke(.white.opacity(0.16), lineWidth: 1)
                        .frame(width: 64, height: 64)
                    Image(systemName: "moon.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(mint)
                }

                if isRecording, let recordingStartDate {
                    TimelineView(.periodic(from: recordingStartDate, by: 1)) { context in
                        Text("录制中 · \(formatElapsed(from: recordingStartDate, to: context.date))")
                            .font(.system(size: 24, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                    }
                } else {
                    Text(isRecording ? "录制中" : "省电模式")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(.white)
                }

                VStack(spacing: 6) {
                    Text("保持前台黑屏低亮度运行，按电源键锁屏可能中断录像。")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.62))
                        .multilineTextAlignment(.center)
                    if let remainingDuration {
                        Text("约可继续录制 \(formatRemainingDuration(remainingDuration))")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.68))
                    }
                }

                if let warning {
                    Label(warning.message, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.yellow)
                        .multilineTextAlignment(.center)
                }

                HStack(spacing: 10) {
                    Button(action: exit) {
                        Text("退出省电")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(surface2, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(.white.opacity(0.16), lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)

                    if isRecording {
                        Button(action: stopRecording) {
                            Text("停止录制")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(red, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: 280)
                .padding(.top, 6)
            }
            .padding(32)
        }
    }

    private func formatElapsed(from startDate: Date, to currentDate: Date) -> String {
        let elapsedSeconds = max(0, Int(currentDate.timeIntervalSince(startDate)))
        return String(format: "%02d:%02d", elapsedSeconds / 60, elapsedSeconds % 60)
    }

    private func formatRemainingDuration(_ duration: TimeInterval) -> String {
        let totalMinutes = max(0, Int(duration) / 60)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 {
            return "\(hours)小时\(minutes)分"
        }
        return "\(minutes)分钟"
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
