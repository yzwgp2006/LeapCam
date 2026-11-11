import Combine
import Foundation
import UIKit

enum PowerConnectionState: String, Codable, Equatable {
    case unknown
    case unplugged
    case charging
    case full

    var isConnectedToPower: Bool {
        self == .charging || self == .full
    }

    var title: String {
        switch self {
        case .unknown: "未知"
        case .unplugged: "使用电池"
        case .charging: "正在充电"
        case .full: "已充满"
        }
    }

    init(_ state: UIDevice.BatteryState) {
        switch state {
        case .unplugged: self = .unplugged
        case .charging: self = .charging
        case .full: self = .full
        default: self = .unknown
        }
    }
}

enum EnergyThermalState: Int, Codable, Comparable, Equatable {
    case nominal
    case fair
    case serious
    case critical

    static func < (lhs: EnergyThermalState, rhs: EnergyThermalState) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var title: String {
        switch self {
        case .nominal: "正常"
        case .fair: "轻微升温"
        case .serious: "温度较高"
        case .critical: "温度过高"
        }
    }

    init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        default: self = .nominal
        }
    }
}

struct DevicePowerSnapshot: Equatable {
    let measuredAt: Date
    let batteryLevel: Int?
    let connectionState: PowerConnectionState
    let thermalState: EnergyThermalState
    let isLowPowerModeEnabled: Bool

    static var unavailable: DevicePowerSnapshot {
        DevicePowerSnapshot(
            measuredAt: Date(),
            batteryLevel: nil,
            connectionState: .unknown,
            thermalState: .nominal,
            isLowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
    }
}

/// 统一监听系统公开的设备电源状态，供健康告警和能耗会话共同复用。
@MainActor
final class DevicePowerMonitor: ObservableObject {
    @Published private(set) var snapshot = DevicePowerSnapshot.unavailable

    private var monitoringTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    /// 开启系统电量监听，并每分钟补充一次会话快照。
    func start() {
        guard monitoringTask == nil else { return }
        UIDevice.current.isBatteryMonitoringEnabled = true
        registerObservers()
        refresh()

        monitoringTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        }
    }

    /// 立即读取设备当前电量、供电、温度和低电量模式。
    func refresh() {
        let level = UIDevice.current.batteryLevel
        snapshot = DevicePowerSnapshot(
            measuredAt: Date(),
            batteryLevel: level >= 0 ? max(0, min(100, Int((level * 100).rounded()))) : nil,
            connectionState: PowerConnectionState(UIDevice.current.batteryState),
            thermalState: EnergyThermalState(ProcessInfo.processInfo.thermalState),
            isLowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
    }

    /// 停止全局监听，主要用于测试和进程生命周期收口。
    func stop() {
        monitoringTask?.cancel()
        monitoringTask = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        UIDevice.current.isBatteryMonitoringEnabled = false
    }

    private func registerObservers() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            UIDevice.batteryLevelDidChangeNotification,
            UIDevice.batteryStateDidChangeNotification,
            ProcessInfo.thermalStateDidChangeNotification,
            Notification.Name.NSProcessInfoPowerStateDidChange
        ]
        observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
        }
    }
}
