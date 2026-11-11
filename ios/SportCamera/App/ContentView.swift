import SwiftUI

enum MainSection: String, CaseIterable, Identifiable {
    case camera = "相机"
    case library = "资源库"
    case settings = "设置"

    var id: String { rawValue }

    var systemImageName: String {
        switch self {
        case .camera:
            "camera.fill"
        case .library:
            "rectangle.stack.fill"
        case .settings:
            "gearshape.fill"
        }
    }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var powerMonitor: DevicePowerMonitor
    @EnvironmentObject private var energySessionMonitor: EnergySessionMonitor
    @State private var selectedSection: MainSection = .camera
    @State private var selectedLensMode: CameraLensMode = .wide

    var body: some View {
        selectedContent
        .task {
            startEnergyMonitoring()
        }
        .onChange(of: scenePhase) { _, newValue in
            updateForegroundState(newValue)
        }
        .onChange(of: selectedSection) { _, newValue in
            updateCameraVisibility(newValue)
        }
        .onChange(of: appState.recordingState) { _, newValue in
            updateRecordingState(newValue)
        }
        .onChange(of: powerMonitor.snapshot) { _, newValue in
            energySessionMonitor.recordPowerSnapshot(newValue)
        }
    }

    /// 启动全局电源监听，并以当前页面状态创建本次能耗会话。
    private func startEnergyMonitoring() {
        powerMonitor.start()
        let isForeground = scenePhase == .active
        let isCameraVisible = selectedSection == .camera
        let isRecording = appState.recordingState == .recording
        energySessionMonitor.start(
            initialPower: powerMonitor.snapshot,
            isForeground: isForeground,
            isCameraVisible: isCameraVisible,
            isRecording: isRecording
        )
    }

    /// 同步前后台状态，并在回到前台时刷新系统电源信息。
    private func updateForegroundState(_ newValue: ScenePhase) {
        switch newValue {
        case .active:
            DiagnosticLogger.shared.record(.appForeground)
        case .background:
            DiagnosticLogger.shared.record(.appBackground)
        case .inactive:
            break
        @unknown default:
            break
        }

        let isForeground = newValue == .active
        if isForeground {
            powerMonitor.refresh()
        }
        energySessionMonitor.updateForeground(
            isForeground,
            power: powerMonitor.snapshot
        )
    }

    /// 同步相机页面可见状态。
    private func updateCameraVisibility(_ newValue: MainSection) {
        energySessionMonitor.updateCameraVisibility(newValue == .camera)
    }

    /// 同步实际录像状态。
    private func updateRecordingState(_ newValue: RecordingState) {
        energySessionMonitor.updateRecording(newValue == .recording)
    }

    @ViewBuilder
    private var selectedContent: some View {
        switch selectedSection {
        case .camera:
            CameraView(
                selectedSection: $selectedSection,
                selectedLensMode: $selectedLensMode
            )
            .ignoresSafeArea()
        case .library:
            SectionContainer(selectedSection: $selectedSection) {
                MediaLibraryView()
            }
        case .settings:
            SectionContainer(selectedSection: $selectedSection) {
                SettingsView()
            }
        }
    }
}

struct SectionSwitchBar: View {
    @Binding var selectedSection: MainSection
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var voiceprintService = VoiceprintService.shared

    var body: some View {
        HStack(spacing: 4) {
            ForEach(MainSection.allCases) { section in
                let isSelected = selectedSection == section

                Button {
                    selectedSection = section
                } label: {
                    Label(section.rawValue, systemImage: section.systemImageName)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(isSelected ? Color(red: 0.04, green: 0.13, blue: 0.17) : .white.opacity(0.78))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(isSelected ? Color(red: 0.36, green: 0.85, blue: 0.78) : .clear)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isNavigationLocked && section != selectedSection)
                .opacity(isNavigationLocked && section != selectedSection ? 0.42 : 1)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(4)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.03, green: 0.10, blue: 0.14).opacity(0.96))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(.white.opacity(0.14), lineWidth: 1)
                }
        }
    }

    private var isNavigationLocked: Bool {
        if appState.wirelessTransferCoordinator.isRunning {
            return true
        }
        if voiceprintService.isEnrollmentActive {
            return true
        }
        switch appState.recordingState {
        case .recording, .finishing, .exporting:
            return true
        default:
            return false
        }
    }
}

private struct SectionContainer<Content: View>: View {
    @Binding var selectedSection: MainSection
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            SectionSwitchBar(selectedSection: $selectedSection)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 8)
                .background(.black)
            content
        }
    }
}

#Preview {
    let appState = AppState()
    ContentView()
        .environmentObject(appState)
        .environmentObject(appState.powerMonitor)
        .environmentObject(appState.energySessionMonitor)
}
