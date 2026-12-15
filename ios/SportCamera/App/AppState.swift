import Combine
import Foundation

@MainActor
final class AppState: ObservableObject {
    private enum SettingsKey {
        static let selectedPreRecordDuration = "selectedPreRecordDuration"
        static let selectedVideoQuality = "selectedVideoQuality"
        static let selectedFrameRate = "selectedFrameRate"
        static let selectedLensMode = "selectedLensMode"
        static let automaticStopDuration = "automaticStopDuration"
        static let isGridEnabled = "isGridEnabled"
        static let isLevelEnabled = "isLevelEnabled"
        static let isStabilizationEnabled = "isStabilizationEnabled"
        static let isVoiceControlEnabled = "isVoiceControlEnabled"
        static let voiceStartPhrase = "voiceStartPhrase"
        static let voiceStopPhrase = "voiceStopPhrase"
    }

    private let userDefaults: UserDefaults

    @Published var recordingState: RecordingState = .idle
    @Published var selectedPreRecordDuration: TimeInterval {
        didSet { userDefaults.set(selectedPreRecordDuration, forKey: SettingsKey.selectedPreRecordDuration) }
    }
    @Published var selectedVideoQuality: CameraVideoQuality {
        didSet { userDefaults.set(selectedVideoQuality.rawValue, forKey: SettingsKey.selectedVideoQuality) }
    }
    @Published var selectedFrameRate: Int {
        didSet { userDefaults.set(selectedFrameRate, forKey: SettingsKey.selectedFrameRate) }
    }
    @Published var selectedLensMode: CameraLensMode {
        didSet { userDefaults.set(selectedLensMode.rawValue, forKey: SettingsKey.selectedLensMode) }
    }
    @Published var automaticStopDuration: TimeInterval {
        didSet { userDefaults.set(automaticStopDuration, forKey: SettingsKey.automaticStopDuration) }
    }
    @Published var isGridEnabled: Bool {
        didSet { userDefaults.set(isGridEnabled, forKey: SettingsKey.isGridEnabled) }
    }
    @Published var isLevelEnabled: Bool {
        didSet { userDefaults.set(isLevelEnabled, forKey: SettingsKey.isLevelEnabled) }
    }
    @Published var isStabilizationEnabled: Bool {
        didSet { userDefaults.set(isStabilizationEnabled, forKey: SettingsKey.isStabilizationEnabled) }
    }
    @Published var isVoiceControlEnabled: Bool {
        didSet {
            if isVoiceControlEnabled, voiceCommandConfiguration.validationError != nil {
                isVoiceControlEnabled = false
            }
            userDefaults.set(isVoiceControlEnabled, forKey: SettingsKey.isVoiceControlEnabled)
        }
    }
    @Published var voiceStartPhrase: String {
        didSet {
            userDefaults.set(voiceStartPhrase, forKey: SettingsKey.voiceStartPhrase)
            disableInvalidVoiceControlIfNeeded()
        }
    }
    @Published var voiceStopPhrase: String {
        didSet {
            userDefaults.set(voiceStopPhrase, forKey: SettingsKey.voiceStopPhrase)
            disableInvalidVoiceControlIfNeeded()
        }
    }
    @Published var lastErrorMessage: String?

    let recordingRepository: RecordingRepository
    let wirelessTransferCoordinator: WirelessTransferCoordinator
    let powerMonitor: DevicePowerMonitor
    let energySessionMonitor: EnergySessionMonitor
    private var cancellables: Set<AnyCancellable> = []

    init(
        userDefaults: UserDefaults = .standard,
        energyRepository: EnergySessionRepository = EnergySessionRepository()
    ) {
        self.userDefaults = userDefaults
        let recordingRepository = RecordingRepository()
        self.recordingRepository = recordingRepository
        wirelessTransferCoordinator = WirelessTransferCoordinator()
        powerMonitor = DevicePowerMonitor()
        energySessionMonitor = EnergySessionMonitor(
            repository: energyRepository,
            userDefaults: userDefaults
        )

        if userDefaults.object(forKey: SettingsKey.selectedPreRecordDuration) != nil {
            selectedPreRecordDuration = userDefaults.double(forKey: SettingsKey.selectedPreRecordDuration)
        } else {
            selectedPreRecordDuration = 15
        }

        if let savedQuality = userDefaults.string(forKey: SettingsKey.selectedVideoQuality),
           let videoQuality = CameraVideoQuality(rawValue: savedQuality) {
            selectedVideoQuality = videoQuality
        } else {
            selectedVideoQuality = .hd1080
        }

        selectedFrameRate = userDefaults.object(forKey: SettingsKey.selectedFrameRate) as? Int ?? 30
        if let savedLens = userDefaults.string(forKey: SettingsKey.selectedLensMode),
           let lensMode = CameraLensMode(rawValue: savedLens) {
            selectedLensMode = lensMode
        } else {
            selectedLensMode = .wide
        }
        automaticStopDuration = userDefaults.object(forKey: SettingsKey.automaticStopDuration) != nil
            ? userDefaults.double(forKey: SettingsKey.automaticStopDuration)
            : 0

        isGridEnabled = userDefaults.object(forKey: SettingsKey.isGridEnabled) as? Bool ?? true
        isLevelEnabled = userDefaults.object(forKey: SettingsKey.isLevelEnabled) as? Bool ?? true
        isStabilizationEnabled = userDefaults.object(forKey: SettingsKey.isStabilizationEnabled) as? Bool ?? true
        isVoiceControlEnabled = userDefaults.object(forKey: SettingsKey.isVoiceControlEnabled) as? Bool ?? false
        voiceStartPhrase = userDefaults.string(forKey: SettingsKey.voiceStartPhrase) ?? "相机开始拍摄"
        voiceStopPhrase = userDefaults.string(forKey: SettingsKey.voiceStopPhrase) ?? "拍摄结束收工"
        if isVoiceControlEnabled, voiceCommandConfiguration.validationError != nil {
            isVoiceControlEnabled = false
            userDefaults.set(false, forKey: SettingsKey.isVoiceControlEnabled)
        }

        wirelessTransferCoordinator.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        recordingRepository.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    /// 返回当前口令配置，供设置校验和识别使用同一规则。
    var voiceCommandConfiguration: VoiceCommandConfiguration {
        VoiceCommandConfiguration(startPhrase: voiceStartPhrase, stopPhrase: voiceStopPhrase)
    }

    /// 口令变为冲突配置时立即关闭语音控制。
    private func disableInvalidVoiceControlIfNeeded() {
        guard isVoiceControlEnabled, voiceCommandConfiguration.validationError != nil else { return }
        isVoiceControlEnabled = false
    }
}
