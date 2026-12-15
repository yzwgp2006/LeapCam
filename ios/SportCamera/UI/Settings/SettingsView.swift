import SwiftUI

private enum SettingsRoute: Hashable {
    case energy
    case logs
}

struct SettingsView: View {
    @Binding var isTabBarHidden: Bool
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var powerMonitor: DevicePowerMonitor
    @EnvironmentObject private var energySessionMonitor: EnergySessionMonitor
    @ObservedObject private var voiceprintService = VoiceprintService.shared
    @State private var isDeleteVoiceprintConfirmationPresented = false
    @State private var navigationPath: [SettingsRoute] = []

    private let quietBg = Color(red: 0.027, green: 0.051, blue: 0.071)
    private let quietSurface = Color(red: 0.055, green: 0.090, blue: 0.122)
    private let quietMint = Color(red: 0.306, green: 0.878, blue: 0.776)

    var body: some View {
        NavigationStack(path: $navigationPath) {
            Form {
                Section("画质") {
                    Picker("清晰度", selection: $appState.selectedVideoQuality) {
                        ForEach(CameraVideoQuality.allCases) { quality in
                            Text(quality.title).tag(quality)
                        }
                    }
                    Picker("帧率", selection: $appState.selectedFrameRate) {
                        ForEach(supportedFrameRates, id: \.self) { frameRate in
                            Text("\(frameRate) fps").tag(frameRate)
                        }
                    }
                    .disabled(supportedFrameRates.isEmpty)
                    if supportedFrameRates.isEmpty {
                        Text("当前设备不支持所选清晰度。")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                .listRowBackground(quietSurface)

                Section("预录制") {
                    Picker("预录制时长", selection: $appState.selectedPreRecordDuration) {
                        Text("禁用").tag(TimeInterval(0))
                        Text("5 秒").tag(TimeInterval(5))
                        Text("10 秒").tag(TimeInterval(10))
                        Text("15 秒").tag(TimeInterval(15))
                        Text("30 秒").tag(TimeInterval(30))
                        Text("1 分钟").tag(TimeInterval(60))
                        Text("2 分钟").tag(TimeInterval(120))
                    }
                }
                .listRowBackground(quietSurface)

                Section("拍摄辅助") {
                    Toggle("九宫格", isOn: $appState.isGridEnabled)
                    Toggle("水平仪", isOn: $appState.isLevelEnabled)
                    Toggle("运动防抖", isOn: $appState.isStabilizationEnabled)
                    LabeledContent("物理按键", value: "音量 + 开始 / 音量 - 停止")
                    Text("物理按键仅在 iOS 17.2 及以上、App 前台相机页面内生效。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(quietSurface)

                Section("自动停止") {
                    Picker("录制时长", selection: $appState.automaticStopDuration) {
                        ForEach(automaticStopOptions, id: \.duration) { option in
                            Text(option.title).tag(option.duration)
                        }
                    }
                    Text("启用后，每次开始录像会在达到设定时长时自动停止并保存。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(quietSurface)

                Section("语音控制") {
                    Toggle("启用语音控制", isOn: voiceControlBinding)
                    TextField("开始录制口令", text: $appState.voiceStartPhrase)
                    TextField("停止录制口令", text: $appState.voiceStopPhrase)

                    if let validationError = appState.voiceCommandConfiguration.validationError {
                        Label(validationError.localizedDescription, systemImage: "xmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }

                    if hasShortVoicePhrase {
                        Label("口令过短会增加误触发风险，建议至少使用 4 个字。", systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }

                    Text("建议口令：开始使用“相机开始拍摄”，停止使用“拍摄结束收工”。两条口令应有明显差异，并避免使用日常对话中的常见短词。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("使用设备本地中文语音识别，仅在 App 前台相机页面内生效。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(quietSurface)

                Section("声纹绑定") {
                    Toggle("仅响应已录入用户", isOn: $voiceprintService.isEnabled)
                        .disabled(!voiceprintService.isEnrolled)

                    LabeledContent("录入进度", value: "\(voiceprintService.sampleCount) / \(VoiceprintService.requiredSampleCount)")
                    ProgressView(
                        value: Double(voiceprintService.sampleCount),
                        total: Double(VoiceprintService.requiredSampleCount)
                    )

                    if voiceprintService.sampleCount < VoiceprintService.requiredSampleCount {
                        Button {
                            Task { await voiceprintService.recordEnrollmentSample() }
                        } label: {
                            if voiceprintService.isPreparing || voiceprintService.isProcessing {
                                HStack {
                                    ProgressView()
                                    Text(voiceprintService.isPreparing ? "正在准备模型…" : "正在生成声纹…")
                                }
                            } else if voiceprintService.isRecording {
                                Label("录音中…", systemImage: "waveform")
                            } else {
                                Label("录入第 \(voiceprintService.sampleCount + 1) 条", systemImage: "mic.fill")
                            }
                        }
                        .disabled(voiceprintService.isPreparing || voiceprintService.isRecording || voiceprintService.isProcessing)
                    }

                    if voiceprintService.sampleCount > 0 {
                        Button("重新录入声纹", role: .destructive) {
                            isDeleteVoiceprintConfirmationPresented = true
                        }
                        .disabled(voiceprintService.isPreparing || voiceprintService.isRecording || voiceprintService.isProcessing)
                    }

                    Text(voiceprintPrompt)
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    if let statusMessage = voiceprintService.statusMessage {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(voiceprintService.isEnrolled ? .green : .secondary)
                    }

                    Text("声纹模型已内置在 App 中，无需联网即可录入和验证。只保存受系统文件保护的声纹向量，不保留原始录音。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("声纹能力由 FluidAudio 和 WeSpeaker 提供，模型采用 CC BY 4.0 许可。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .listRowBackground(quietSurface)

                Section("能耗统计") {
                    LabeledContent("当前电量", value: currentBatteryText)
                    if let currentSession = energySessionMonitor.currentSession {
                        LabeledContent(
                            "今日可观测耗电",
                            value: currentSession.observedBatteryDrop > 0
                                ? "\(currentSession.observedBatteryDrop) 个百分点"
                                : "少于 1 个百分点"
                        )
                        LabeledContent(
                            "今日前台时长",
                            value: formattedEnergyDuration(currentSession.foregroundDuration)
                        )
                    }

                    NavigationLink(value: SettingsRoute.energy) {
                        Label("查看详细统计", systemImage: "chart.xyaxis.line")
                    }

                    Picker("保留最近记录", selection: energyHistoryLimitBinding) {
                        ForEach(EnergySessionMonitor.allowedHistoryLimits, id: \.self) { limit in
                            Text("\(limit) 次").tag(limit)
                        }
                    }

                    Text("调低历史数量会立即删除超出上限的最旧记录。统计为设备电量变化，不代表 App 独占功耗。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    if let errorMessage = energySessionMonitor.persistenceErrorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                .listRowBackground(quietSurface)

                Section("诊断") {
                    NavigationLink(value: SettingsRoute.logs) {
                        Label("诊断日志", systemImage: "doc.text.magnifyingglass")
                    }
                    Text("查看、分享或清空保存在本机的运行诊断记录。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(quietSurface)

                Section("系统限制") {
                    Text("iOS 不保证第三方 App 在锁屏后继续录像。省电模式会采用前台黑屏低亮度方式实现。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(quietSurface)
            }
            .scrollContentBackground(.hidden)
            .background(quietBg.ignoresSafeArea())
            .tint(quietMint)
            .preferredColorScheme(.dark)
            .navigationTitle("设置")
            .toolbarBackground(quietBg, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .energy:
                    EnergyStatisticsView()
                case .logs:
                    DiagnosticLogView()
                }
            }
            .onChange(of: navigationPath) { _, newPath in
                isTabBarHidden = !newPath.isEmpty
            }
            .onAppear(perform: validateSelectedFrameRate)
            .onChange(of: appState.selectedVideoQuality) { _, _ in
                validateSelectedFrameRate()
            }
            .onDisappear {
                voiceprintService.cancelEnrollment()
            }
            .confirmationDialog("重新录入声纹？", isPresented: $isDeleteVoiceprintConfirmationPresented, titleVisibility: .visible) {
                Button("删除并重新录入", role: .destructive) {
                    voiceprintService.deleteVoiceprint()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("现有声纹向量会被删除，需要重新录入 5 条样本。")
            }
        }
    }

    private var supportedFrameRates: [Int] {
        CameraCapabilityProvider().supportedFrameRates(for: appState.selectedVideoQuality)
    }

    private var energyHistoryLimitBinding: Binding<Int> {
        Binding(
            get: { energySessionMonitor.historyLimit },
            set: { energySessionMonitor.setHistoryLimit($0) }
        )
    }

    private var currentBatteryText: String {
        guard let level = powerMonitor.snapshot.batteryLevel else { return "不可用" }
        return "\(level)% · \(powerMonitor.snapshot.connectionState.title)"
    }

    private func formattedEnergyDuration(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration.rounded()))
        if seconds >= 3600 {
            return "\(seconds / 3600)小时\((seconds % 3600) / 60)分"
        }
        if seconds >= 60 {
            return "\(seconds / 60)分\(seconds % 60)秒"
        }
        return "\(seconds)秒"
    }

    /// 阻止在口令为空或冲突时启用语音控制。
    private var voiceControlBinding: Binding<Bool> {
        Binding(
            get: { appState.isVoiceControlEnabled },
            set: { isEnabled in
                guard !isEnabled || appState.voiceCommandConfiguration.validationError == nil else { return }
                appState.isVoiceControlEnabled = isEnabled
            }
        )
    }

    private var automaticStopOptions: [(title: String, duration: TimeInterval)] {
        [
            ("不自动停止", 0),
            ("10 秒", 10),
            ("30 秒", 30),
            ("1 分钟", 60),
            ("2 分钟", 120),
            ("5 分钟", 300),
            ("10 分钟", 600)
        ]
    }

    /// 确保清晰度变化后仍使用当前设备支持的帧率。
    private func validateSelectedFrameRate() {
        guard !supportedFrameRates.contains(appState.selectedFrameRate) else { return }
        guard let fallbackFrameRate = supportedFrameRates.contains(30) ? 30 : supportedFrameRates.first else {
            return
        }
        appState.selectedFrameRate = fallbackFrameRate
    }

    private var hasShortVoicePhrase: Bool {
        let startCount = appState.voiceStartPhrase.trimmingCharacters(in: .whitespacesAndNewlines).count
        let stopCount = appState.voiceStopPhrase.trimmingCharacters(in: .whitespacesAndNewlines).count
        return startCount < 4 || stopCount < 4
    }

    private var voiceprintPrompt: String {
        let phrase = voiceprintService.sampleCount.isMultiple(of: 2)
            ? appState.voiceStartPhrase
            : appState.voiceStopPhrase
        return "点击录入后，在 4 秒内清晰说一遍“\(phrase)”。开始和停止口令交替录入，有助于适应两种命令。"
    }
}

#Preview {
    let appState = AppState()
    SettingsView(isTabBarHidden: .constant(false))
        .environmentObject(appState)
        .environmentObject(appState.powerMonitor)
        .environmentObject(appState.energySessionMonitor)
}
