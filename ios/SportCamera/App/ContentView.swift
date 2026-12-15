import SwiftUI

enum MainSection: String, CaseIterable, Identifiable {
    case camera = "相机"
    case library = "媒体库"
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
    @State private var isTabBarHidden = false

    var body: some View {
        selectedContent
            .task {
                startEnergyMonitoring()
            }
            .onChange(of: scenePhase) { _, newValue in
                updateForegroundState(newValue)
                if newValue == .background {
                    Task {
                        await appState.wirelessTransferCoordinator.interrupt(
                            reason: "已进入后台或锁屏，返回后请重新启动传输服务。"
                        )
                    }
                }
            }
            .onChange(of: selectedSection) { _, newValue in
                isTabBarHidden = false
                updateCameraVisibility(newValue)
            }
            .onChange(of: appState.recordingState) { _, newValue in
                updateRecordingState(newValue)
            }
            .onChange(of: powerMonitor.snapshot) { _, newValue in
                energySessionMonitor.recordPowerSnapshot(newValue)
            }
    }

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

    private func updateCameraVisibility(_ newValue: MainSection) {
        energySessionMonitor.updateCameraVisibility(newValue == .camera)
    }

    private func updateRecordingState(_ newValue: RecordingState) {
        energySessionMonitor.updateRecording(newValue == .recording)
    }

    @ViewBuilder
    private var selectedContent: some View {
        switch selectedSection {
        case .camera:
            CameraView(
                selectedSection: $selectedSection,
                selectedLensMode: $appState.selectedLensMode
            )
            .ignoresSafeArea()
        case .library:
            SectionContainer(selectedSection: $selectedSection, isTabBarHidden: $isTabBarHidden) {
                MediaLibraryView(isTabBarHidden: $isTabBarHidden)
            }
        case .settings:
            SectionContainer(selectedSection: $selectedSection, isTabBarHidden: $isTabBarHidden) {
                SettingsView(isTabBarHidden: $isTabBarHidden)
            }
        }
    }
}

/// 媒体库与设置页容器：一级页面展示静速悬浮圆角 TabBar，进入二级详情页自动隐藏底栏。
private struct SectionContainer<Content: View>: View {
    @Binding var selectedSection: MainSection
    @Binding var isTabBarHidden: Bool
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var voiceprintService = VoiceprintService.shared
    @ViewBuilder let content: Content

    private let quietBg = Color(red: 0.027, green: 0.051, blue: 0.071)
    private let quietMint = Color(red: 0.306, green: 0.878, blue: 0.776)

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !isTabBarHidden {
                floatingBottomBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(quietBg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.18), value: isTabBarHidden)
    }

    private var floatingBottomBar: some View {
        HStack(spacing: 4) {
            ForEach(MainSection.allCases) { section in
                let isSelected = selectedSection == section
                Button {
                    selectedSection = section
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: section.systemImageName)
                            .font(.system(size: 18, weight: .semibold))
                        Text(section.rawValue)
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    .foregroundStyle(
                        isSelected
                            ? quietMint
                            : Color(red: 0.514, green: 0.600, blue: 0.643)
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 17, style: .continuous)
                                .fill(quietMint.opacity(0.14))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isNavigationLocked && section != selectedSection)
                .opacity(isNavigationLocked && section != selectedSection ? 0.42 : 1)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(5)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color(red: 0.063, green: 0.106, blue: 0.141).opacity(0.92))
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Color(red: 0.839, green: 0.918, blue: 0.949).opacity(0.16), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(
            LinearGradient(
                colors: [quietBg.opacity(0), quietBg.opacity(0.96)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }

    private var isNavigationLocked: Bool {
        if appState.wirelessTransferCoordinator.isStarting || appState.wirelessTransferCoordinator.isStopping {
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

#Preview {
    let appState = AppState()
    ContentView()
        .environmentObject(appState)
        .environmentObject(appState.powerMonitor)
        .environmentObject(appState.energySessionMonitor)
}
