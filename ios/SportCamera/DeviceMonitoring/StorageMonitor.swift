import Combine
import Foundation

struct StorageMonitor {
    private let monitoredURL = URL.applicationSupportDirectory

    /// 读取 App 数据所在磁盘卷可用于重要内容的剩余空间。
    func availableCapacityForImportantUsage() -> Int64? {
        let values = try? monitoredURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// 判断磁盘是否保留了完成录像和导出所需的最低安全空间。
    func hasEnoughSpace(minimumBytes: Int64 = 500 * 1024 * 1024) -> Bool {
        guard let available = availableCapacityForImportantUsage() else { return false }
        return available > minimumBytes
    }
}

enum DeviceHealthWarning: Equatable, Identifiable {
    case storageLow(TimeInterval?)
    case storageCritical
    case batteryLow(Int)
    case batteryCritical(Int)
    case thermalSerious
    case thermalCritical

    var id: String {
        switch self {
        case .storageLow: "storageLow"
        case .storageCritical: "storageCritical"
        case .batteryLow: "batteryLow"
        case .batteryCritical: "batteryCritical"
        case .thermalSerious: "thermalSerious"
        case .thermalCritical: "thermalCritical"
        }
    }

    var message: String {
        switch self {
        case .storageLow(let remainingDuration):
            if let remainingDuration {
                return "存储空间偏低，约可继续录制 \(Self.format(duration: remainingDuration))。"
            }
            return "存储空间偏低，请及时清理视频。"
        case .storageCritical:
            return "存储空间严重不足，将优先保存当前录像。"
        case .batteryLow(let percentage):
            return "电量剩余 \(percentage)%，建议连接电源。"
        case .batteryCritical(let percentage):
            return "电量仅剩 \(percentage)%，录像可能随时中断。"
        case .thermalSerious:
            return "设备温度较高，长时间录像可能中断。"
        case .thermalCritical:
            return "设备温度过高，请尽快停止录像并降温。"
        }
    }

    fileprivate var priority: Int {
        switch self {
        case .storageCritical: 6
        case .thermalCritical: 5
        case .batteryCritical: 4
        case .storageLow: 3
        case .thermalSerious: 2
        case .batteryLow: 1
        }
    }

    private static func format(duration: TimeInterval) -> String {
        let totalMinutes = max(0, Int(duration) / 60)
        if totalMinutes >= 60 {
            return "\(totalMinutes / 60)小时\(totalMinutes % 60)分钟"
        }
        return "\(totalMinutes)分钟"
    }
}

@MainActor
final class DeviceHealthMonitor: ObservableObject {
    @Published private(set) var availableStorageBytes: Int64?
    @Published private(set) var estimatedRemainingDuration: TimeInterval?
    @Published private(set) var batteryLevel: Int?
    @Published private(set) var batteryState: PowerConnectionState = .unknown
    @Published private(set) var thermalState: EnergyThermalState = .nominal
    @Published private(set) var warnings: [DeviceHealthWarning] = []

    var highestPriorityWarning: DeviceHealthWarning? { warnings.first }
    var isStorageCritical: Bool { warnings.contains(.storageCritical) }

    private let storageMonitor = StorageMonitor()
    private let diagnosticLogger = DiagnosticLogger.shared
    private var bytesPerSecond = 1_500_000.0
    private var lastQuality: CameraVideoQuality?
    private var isPreRecordEnabled = true
    private var monitoringTask: Task<Void, Never>?
    private var powerObservation: AnyCancellable?

    /// 启动低频存储轮询，并复用全局电源状态生成健康告警。
    func start(powerMonitor: DevicePowerMonitor) {
        guard monitoringTask == nil else { return }
        applyPowerSnapshot(powerMonitor.snapshot)
        powerObservation = powerMonitor.$snapshot.sink { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.applyPowerSnapshot(snapshot)
            }
        }
        refreshStorage()

        monitoringTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                self?.refreshStorage()
            }
        }
    }

    /// 停止所有设备状态监听，防止重复计时器和通知观察者。
    func stop() {
        monitoringTask?.cancel()
        monitoringTask = nil
        powerObservation?.cancel()
        powerObservation = nil
    }

    /// 使用平滑后的片段码率更新剩余录像时长估算，避免 VBR 码率瞬时抖动导致界面时长乱跳。
    func updateRecordingEstimate(
        measuredBytesPerSecond: Double?,
        quality: CameraVideoQuality,
        isPreRecordEnabled: Bool
    ) {
        let fallback = fallbackBytesPerSecond(for: quality)
        let configChanged = (lastQuality != quality) || (self.isPreRecordEnabled != isPreRecordEnabled)
        lastQuality = quality
        self.isPreRecordEnabled = isPreRecordEnabled

        if configChanged {
            bytesPerSecond = fallback
        }
        if let measuredBytesPerSecond, measuredBytesPerSecond > 0 {
            let clamped = min(max(measuredBytesPerSecond, fallback * 0.5), fallback * 2.5)
            bytesPerSecond = configChanged ? clamped : (bytesPerSecond * 0.88 + clamped * 0.12)
        } else if configChanged {
            bytesPerSecond = fallback
        }
        refreshStorage(forceUpdateEstimate: configChanged)
    }

    private func refreshStorage(forceUpdateEstimate: Bool = false) {
        availableStorageBytes = storageMonitor.availableCapacityForImportantUsage()
        guard let availableStorageBytes else {
            estimatedRemainingDuration = nil
            refreshWarnings()
            return
        }

        let reserveBytes = Int64(750 * 1024 * 1024)
        let safelyUsableBytes = max(0, availableStorageBytes - reserveBytes)
        let exportMultiplier = isPreRecordEnabled ? 2.0 : 1.0
        let rawEstimate = Double(safelyUsableBytes) / max(1, bytesPerSecond * exportMultiplier)
        if forceUpdateEstimate
            || estimatedRemainingDuration == nil
            || rawEstimate <= 15 * 60
            || abs(rawEstimate - (estimatedRemainingDuration ?? 0)) >= 90 {
            estimatedRemainingDuration = rawEstimate
        }
        refreshWarnings()
    }

    private func applyPowerSnapshot(_ snapshot: DevicePowerSnapshot) {
        batteryLevel = snapshot.batteryLevel
        batteryState = snapshot.connectionState
        thermalState = snapshot.thermalState
        refreshWarnings()
    }

    private func refreshWarnings() {
        let previousWarnings = warnings
        var updatedWarnings: [DeviceHealthWarning] = []

        if let availableStorageBytes {
            if availableStorageBytes <= 500 * 1024 * 1024 {
                updatedWarnings.append(.storageCritical)
            } else if availableStorageBytes <= 1_500 * 1024 * 1024
                        || (estimatedRemainingDuration ?? .greatestFiniteMagnitude) <= 10 * 60 {
                updatedWarnings.append(.storageLow(estimatedRemainingDuration))
            }
        }

        switch thermalState {
        case .critical:
            updatedWarnings.append(.thermalCritical)
        case .serious:
            updatedWarnings.append(.thermalSerious)
        default:
            break
        }

        if let batteryLevel, !batteryState.isConnectedToPower {
            if batteryLevel <= 10 {
                updatedWarnings.append(.batteryCritical(batteryLevel))
            } else if batteryLevel <= 20 {
                updatedWarnings.append(.batteryLow(batteryLevel))
            }
        }

        warnings = updatedWarnings.sorted { $0.priority > $1.priority }
        if warnings.contains(.storageCritical), !previousWarnings.contains(.storageCritical),
           let availableStorageBytes {
            diagnosticLogger.record(
                .deviceStorageCritical,
                context: ["availableBytes": String(availableStorageBytes)]
            )
        }
        if warnings.contains(.thermalCritical), !previousWarnings.contains(.thermalCritical) {
            diagnosticLogger.record(
                .deviceThermalWarning,
                context: ["thermalState": "critical"]
            )
        } else if warnings.contains(.thermalSerious), !previousWarnings.contains(.thermalSerious) {
            diagnosticLogger.record(
                .deviceThermalWarning,
                context: ["thermalState": "serious"]
            )
        }
    }

    private func fallbackBytesPerSecond(for quality: CameraVideoQuality) -> Double {
        switch quality {
        case .hd720: 750_000
        case .hd1080: 1_500_000
        case .uhd4K: 5_500_000
        }
    }
}
