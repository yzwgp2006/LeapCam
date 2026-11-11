import Combine
import Foundation

struct EnergyBatterySample: Codable, Equatable, Identifiable {
    let id: UUID
    let timestamp: Date
    let batteryLevel: Int?
    let connectionState: PowerConnectionState
    let thermalState: EnergyThermalState
    let isLowPowerModeEnabled: Bool
}

struct EnergySessionRecord: Codable, Equatable, Identifiable {
    let id: UUID
    let startedAt: Date
    let endedAt: Date
    let foregroundDuration: TimeInterval
    let cameraDuration: TimeInterval
    let recordingDuration: TimeInterval
    let unpluggedDuration: TimeInterval
    let chargingDuration: TimeInterval
    let seriousThermalDuration: TimeInterval
    let criticalThermalDuration: TimeInterval
    let lowPowerModeDuration: TimeInterval
    let startBatteryLevel: Int?
    let endBatteryLevel: Int?
    let observedBatteryDrop: Int
    let observedChargingGain: Int
    let highestThermalState: EnergyThermalState
    let recoveredOnNextLaunch: Bool
    let batterySamples: [EnergyBatterySample]
}

/// 可持久化的会话累计器；所有时长只累计 App 前台活跃区间。
struct EnergySessionAccumulator: Codable, Equatable {
    let id: UUID
    let startedAt: Date
    private(set) var lastUpdatedAt: Date
    private(set) var foregroundDuration: TimeInterval = 0
    private(set) var cameraDuration: TimeInterval = 0
    private(set) var recordingDuration: TimeInterval = 0
    private(set) var unpluggedDuration: TimeInterval = 0
    private(set) var chargingDuration: TimeInterval = 0
    private(set) var seriousThermalDuration: TimeInterval = 0
    private(set) var criticalThermalDuration: TimeInterval = 0
    private(set) var lowPowerModeDuration: TimeInterval = 0
    private(set) var startBatteryLevel: Int?
    private(set) var endBatteryLevel: Int?
    private(set) var observedBatteryDrop = 0
    private(set) var observedChargingGain = 0
    private(set) var highestThermalState: EnergyThermalState = .nominal
    private(set) var batterySamples: [EnergyBatterySample] = []

    private var isForeground: Bool
    private var isCameraVisible: Bool
    private var isRecording: Bool
    private var currentPower: PersistedPowerSnapshot
    private var hasComparablePowerBaseline: Bool

    var isCurrentlyForeground: Bool {
        isForeground
    }

    init(
        id: UUID = UUID(),
        startedAt: Date,
        initialPower: DevicePowerSnapshot,
        isForeground: Bool,
        isCameraVisible: Bool,
        isRecording: Bool
    ) {
        self.id = id
        self.startedAt = startedAt
        lastUpdatedAt = startedAt
        self.isForeground = isForeground
        self.isCameraVisible = isCameraVisible
        self.isRecording = isRecording
        currentPower = PersistedPowerSnapshot(initialPower)
        hasComparablePowerBaseline = isForeground
        startBatteryLevel = initialPower.batteryLevel
        endBatteryLevel = initialPower.batteryLevel
        highestThermalState = isForeground ? initialPower.thermalState : .nominal
        if isForeground {
            appendBatterySample(from: initialPower, at: startedAt, force: true)
        }
    }

    /// 前后台切换时封口当前区间；重新回前台会建立新的电量比较基线。
    mutating func setForeground(
        _ foreground: Bool,
        at date: Date,
        power: DevicePowerSnapshot
    ) {
        advance(to: date)
        guard isForeground != foreground else {
            if foreground {
                replacePowerBaseline(with: power, at: date)
            }
            return
        }

        isForeground = foreground
        hasComparablePowerBaseline = false
        currentPower = PersistedPowerSnapshot(power)
        if foreground {
            replacePowerBaseline(with: power, at: date)
        }
    }

    /// 更新相机页面是否可见，并在切换前累计旧状态持续时间。
    mutating func setCameraVisible(_ visible: Bool, at date: Date) {
        advance(to: date)
        isCameraVisible = visible
    }

    /// 更新实际录像状态，并在切换前累计旧状态持续时间。
    mutating func setRecording(_ recording: Bool, at date: Date) {
        advance(to: date)
        isRecording = recording
    }

    /// 记录电源快照；跨前后台或供电状态切换的电量差不会计入耗电。
    mutating func applyPowerSnapshot(_ snapshot: DevicePowerSnapshot) {
        let eventDate = max(lastUpdatedAt, snapshot.measuredAt)
        advance(to: eventDate)

        if isForeground, hasComparablePowerBaseline,
           let previousLevel = currentPower.batteryLevel,
           let currentLevel = snapshot.batteryLevel {
            if currentPower.connectionState == .unplugged,
               snapshot.connectionState == .unplugged,
               currentLevel < previousLevel {
                observedBatteryDrop += previousLevel - currentLevel
            } else if currentPower.connectionState.isConnectedToPower,
                      snapshot.connectionState.isConnectedToPower,
                      currentLevel > previousLevel {
                observedChargingGain += currentLevel - previousLevel
            }
        }

        currentPower = PersistedPowerSnapshot(snapshot)
        if isForeground {
            hasComparablePowerBaseline = true
            updateBatteryEndpoints(with: snapshot.batteryLevel)
            highestThermalState = max(highestThermalState, snapshot.thermalState)
            appendBatterySample(from: snapshot, at: eventDate)
        } else {
            hasComparablePowerBaseline = false
        }
    }

    /// 生成当前展示或最终归档记录，不修改原累计器。
    func makeRecord(at date: Date, recoveredOnNextLaunch: Bool) -> EnergySessionRecord {
        var copy = self
        copy.advance(to: date)
        return EnergySessionRecord(
            id: copy.id,
            startedAt: copy.startedAt,
            endedAt: copy.lastUpdatedAt,
            foregroundDuration: copy.foregroundDuration,
            cameraDuration: copy.cameraDuration,
            recordingDuration: copy.recordingDuration,
            unpluggedDuration: copy.unpluggedDuration,
            chargingDuration: copy.chargingDuration,
            seriousThermalDuration: copy.seriousThermalDuration,
            criticalThermalDuration: copy.criticalThermalDuration,
            lowPowerModeDuration: copy.lowPowerModeDuration,
            startBatteryLevel: copy.startBatteryLevel,
            endBatteryLevel: copy.endBatteryLevel,
            observedBatteryDrop: copy.observedBatteryDrop,
            observedChargingGain: copy.observedChargingGain,
            highestThermalState: copy.highestThermalState,
            recoveredOnNextLaunch: recoveredOnNextLaunch,
            batterySamples: copy.batterySamples
        )
    }

    /// 在自然日边界延续当前运行状态，同时重置当天累计值和电量变化基线。
    func continued(at date: Date) -> EnergySessionAccumulator {
        EnergySessionAccumulator(
            startedAt: date,
            initialPower: currentPower.snapshot(at: date),
            isForeground: isForeground,
            isCameraVisible: isCameraVisible,
            isRecording: isRecording
        )
    }

    /// 推进可持久化累计值，缩短 App 异常终止时可能丢失的统计区间。
    mutating func checkpoint(at date: Date) {
        advance(to: date)
    }

    private mutating func advance(to date: Date) {
        guard date > lastUpdatedAt else { return }
        let duration = date.timeIntervalSince(lastUpdatedAt)
        if isForeground {
            foregroundDuration += duration
            if isCameraVisible { cameraDuration += duration }
            if isRecording { recordingDuration += duration }

            switch currentPower.connectionState {
            case .unplugged:
                unpluggedDuration += duration
            case .charging, .full:
                chargingDuration += duration
            case .unknown:
                break
            }

            switch currentPower.thermalState {
            case .serious:
                seriousThermalDuration += duration
            case .critical:
                criticalThermalDuration += duration
            default:
                break
            }
            if currentPower.isLowPowerModeEnabled {
                lowPowerModeDuration += duration
            }
        }
        lastUpdatedAt = date
    }

    private mutating func replacePowerBaseline(with snapshot: DevicePowerSnapshot, at date: Date) {
        currentPower = PersistedPowerSnapshot(snapshot)
        hasComparablePowerBaseline = true
        updateBatteryEndpoints(with: snapshot.batteryLevel)
        highestThermalState = max(highestThermalState, snapshot.thermalState)
        appendBatterySample(from: snapshot, at: date, force: true)
    }

    private mutating func updateBatteryEndpoints(with level: Int?) {
        guard let level else { return }
        if startBatteryLevel == nil { startBatteryLevel = level }
        endBatteryLevel = level
    }

    private mutating func appendBatterySample(
        from snapshot: DevicePowerSnapshot,
        at date: Date,
        force: Bool = false
    ) {
        let sample = EnergyBatterySample(
            id: UUID(),
            timestamp: date,
            batteryLevel: snapshot.batteryLevel,
            connectionState: snapshot.connectionState,
            thermalState: snapshot.thermalState,
            isLowPowerModeEnabled: snapshot.isLowPowerModeEnabled
        )
        if !force, let previous = batterySamples.last {
            let stateChanged = previous.batteryLevel != sample.batteryLevel
                || previous.connectionState != sample.connectionState
                || previous.thermalState != sample.thermalState
                || previous.isLowPowerModeEnabled != sample.isLowPowerModeEnabled
            guard stateChanged || date.timeIntervalSince(previous.timestamp) >= 5 * 60 else { return }
        }
        batterySamples.append(sample)
    }
}

private struct PersistedPowerSnapshot: Codable, Equatable {
    let batteryLevel: Int?
    let connectionState: PowerConnectionState
    let thermalState: EnergyThermalState
    let isLowPowerModeEnabled: Bool

    init(_ snapshot: DevicePowerSnapshot) {
        batteryLevel = snapshot.batteryLevel
        connectionState = snapshot.connectionState
        thermalState = snapshot.thermalState
        isLowPowerModeEnabled = snapshot.isLowPowerModeEnabled
    }

    /// 将持久化状态转换为指定时刻的运行时快照。
    func snapshot(at date: Date) -> DevicePowerSnapshot {
        DevicePowerSnapshot(
            measuredAt: date,
            batteryLevel: batteryLevel,
            connectionState: connectionState,
            thermalState: thermalState,
            isLowPowerModeEnabled: isLowPowerModeEnabled
        )
    }
}

/// 使用独立原子文件保存当前会话和最近历史，避免进程终止时丢失整次统计。
final class EnergySessionRepository {
    private let fileManager: FileManager
    private let rootDirectory: URL
    private let historyURL: URL
    private let activeSessionURL: URL

    init(
        fileManager: FileManager = .default,
        rootDirectory: URL = URL.applicationSupportDirectory
            .appendingPathComponent("EnergySessions", isDirectory: true)
    ) {
        self.fileManager = fileManager
        self.rootDirectory = rootDirectory
        historyURL = rootDirectory.appendingPathComponent("history.json")
        activeSessionURL = rootDirectory.appendingPathComponent("active-session.json")
    }

    func loadHistory() throws -> [EnergySessionRecord] {
        guard fileManager.fileExists(atPath: historyURL.path) else { return [] }
        return try JSONDecoder().decode(
            [EnergySessionRecord].self,
            from: Data(contentsOf: historyURL)
        )
    }

    func loadActiveSession() throws -> EnergySessionAccumulator? {
        guard fileManager.fileExists(atPath: activeSessionURL.path) else { return nil }
        return try JSONDecoder().decode(
            EnergySessionAccumulator.self,
            from: Data(contentsOf: activeSessionURL)
        )
    }

    func saveHistory(_ records: [EnergySessionRecord]) throws {
        try createDirectoryIfNeeded()
        try JSONEncoder().encode(records).write(to: historyURL, options: .atomic)
    }

    func saveActiveSession(_ session: EnergySessionAccumulator) throws {
        try createDirectoryIfNeeded()
        try JSONEncoder().encode(session).write(to: activeSessionURL, options: .atomic)
    }

    func removeActiveSession() throws {
        guard fileManager.fileExists(atPath: activeSessionURL.path) else { return }
        try fileManager.removeItem(at: activeSessionURL)
    }

    private func createDirectoryIfNeeded() throws {
        try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
    }
}

/// 管理今日能耗、跨日归档及历史上限设置。
@MainActor
final class EnergySessionMonitor: ObservableObject {
    static let allowedHistoryLimits = [5, 10, 15, 20, 25, 30]
    private static let persistenceCheckpointInterval: TimeInterval = 60

    @Published private(set) var currentSession: EnergySessionRecord?
    @Published private(set) var history: [EnergySessionRecord]
    @Published private(set) var historyLimit: Int
    @Published private(set) var persistenceErrorMessage: String?

    private enum SettingsKey {
        static let historyLimit = "energyHistoryLimit"
    }

    private let repository: EnergySessionRepository
    private let userDefaults: UserDefaults
    private let calendar: Calendar
    private let diagnosticLogger = DiagnosticLogger.shared
    private var pendingRecoveredSession: EnergySessionAccumulator?
    private var accumulator: EnergySessionAccumulator?
    private var displayTask: Task<Void, Never>?
    private var persistenceWritesAllowed = true

    init(
        repository: EnergySessionRepository = EnergySessionRepository(),
        userDefaults: UserDefaults = .standard,
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.repository = repository
        self.userDefaults = userDefaults
        self.calendar = calendar
        let savedLimit = userDefaults.integer(forKey: SettingsKey.historyLimit)
        historyLimit = Self.allowedHistoryLimits.contains(savedLimit) ? savedLimit : 30

        do {
            history = try repository.loadHistory()
            pendingRecoveredSession = try repository.loadActiveSession()
        } catch {
            history = []
            pendingRecoveredSession = nil
            persistenceWritesAllowed = false
            persistenceErrorMessage = "能耗统计数据读取失败，原文件已保留：\(error.localizedDescription)"
            diagnosticLogger.record(
                .energyPersistenceFailed,
                error: error,
                context: ["operation": "loadEnergySessions"]
            )
        }
    }

    /// 归档上次进程留下的快照，并创建新的本次会话。
    func start(
        initialPower: DevicePowerSnapshot,
        isForeground: Bool,
        isCameraVisible: Bool,
        isRecording: Bool,
        at date: Date = Date()
    ) {
        guard accumulator == nil else { return }

        if persistenceWritesAllowed {
            archivePendingSessionIfNeeded()
        }
        let session = EnergySessionAccumulator(
            startedAt: date,
            initialPower: initialPower,
            isForeground: isForeground,
            isCameraVisible: isCameraVisible,
            isRecording: isRecording
        )
        accumulator = session
        currentSession = session.makeRecord(at: date, recoveredOnNextLaunch: false)
        persistCurrentSession()
        startDisplayUpdates()
    }

    func updateForeground(
        _ isForeground: Bool,
        power: DevicePowerSnapshot,
        at date: Date = Date()
    ) {
        updateAccumulator(at: date) { accumulator in
            accumulator.setForeground(isForeground, at: date, power: power)
        }
    }

    func updateCameraVisibility(_ isVisible: Bool, at date: Date = Date()) {
        updateAccumulator(at: date) { accumulator in
            accumulator.setCameraVisible(isVisible, at: date)
        }
    }

    func updateRecording(_ isRecording: Bool, at date: Date = Date()) {
        updateAccumulator(at: date) { accumulator in
            accumulator.setRecording(isRecording, at: date)
        }
    }

    func recordPowerSnapshot(_ snapshot: DevicePowerSnapshot) {
        updateAccumulator(at: snapshot.measuredAt) { accumulator in
            accumulator.applyPowerSnapshot(snapshot)
        }
    }

    /// 更新历史上限并立即原子裁剪最旧记录。
    func setHistoryLimit(_ limit: Int) {
        guard Self.allowedHistoryLimits.contains(limit), limit != historyLimit else { return }
        guard persistenceWritesAllowed else { return }

        let trimmedHistory = Array(history.prefix(limit))
        do {
            try repository.saveHistory(trimmedHistory)
            history = trimmedHistory
            historyLimit = limit
            userDefaults.set(limit, forKey: SettingsKey.historyLimit)
            persistenceErrorMessage = nil
        } catch {
            persistenceErrorMessage = "历史数量更新失败：\(error.localizedDescription)"
            diagnosticLogger.record(
                .energyPersistenceFailed,
                error: error,
                context: ["operation": "saveHistoryLimit"]
            )
        }
    }

    private func archivePendingSessionIfNeeded() {
        var updatedHistory = history
        if let pendingRecoveredSession {
            let record = pendingRecoveredSession.makeRecord(
                at: pendingRecoveredSession.lastUpdatedAt,
                recoveredOnNextLaunch: true
            )
            updatedHistory.removeAll { $0.id == record.id }
            updatedHistory.append(record)
            updatedHistory.sort { $0.startedAt > $1.startedAt }
        }
        updatedHistory = Array(updatedHistory.prefix(historyLimit))

        do {
            try repository.saveHistory(updatedHistory)
            try repository.removeActiveSession()
            history = updatedHistory
            pendingRecoveredSession = nil
            persistenceErrorMessage = nil
        } catch {
            persistenceWritesAllowed = false
            persistenceErrorMessage = "上次能耗会话归档失败，原快照已保留：\(error.localizedDescription)"
            diagnosticLogger.record(
                .energyPersistenceFailed,
                error: error,
                context: ["operation": "archiveRecoveredSession"]
            )
        }
    }

    /// 在状态变化前先处理跨日，再保存更新后的当天累计器。
    private func updateAccumulator(
        at date: Date,
        _ update: (inout EnergySessionAccumulator) -> Void
    ) {
        guard rollOverDayIfNeeded(at: date) else { return }
        guard var accumulator else { return }
        update(&accumulator)
        self.accumulator = accumulator
        currentSession = accumulator.makeRecord(at: date, recoveredOnNextLaunch: false)
        persistCurrentSession()
    }

    /// 跨越本地午夜时归档有前台使用的日期；后台跨过的空日期不生成记录。
    @discardableResult
    private func rollOverDayIfNeeded(at date: Date) -> Bool {
        guard var nextAccumulator = accumulator else { return true }
        var updatedHistory = history
        var didRollOver = false

        while let boundary = calendar.date(
            byAdding: .day,
            value: 1,
            to: calendar.startOfDay(for: nextAccumulator.startedAt)
        ), date >= boundary {
            let record = nextAccumulator.makeRecord(at: boundary, recoveredOnNextLaunch: false)
            if record.foregroundDuration > 0 {
                updatedHistory.removeAll { $0.id == record.id }
                updatedHistory.append(record)
                updatedHistory.sort { $0.startedAt > $1.startedAt }
                updatedHistory = Array(updatedHistory.prefix(historyLimit))
            }

            let continuationDate = nextAccumulator.isCurrentlyForeground ? boundary : date
            nextAccumulator = nextAccumulator.continued(at: continuationDate)
            didRollOver = true
            if continuationDate == date { break }
        }

        guard didRollOver else { return true }
        guard persistenceWritesAllowed else { return false }
        do {
            try repository.saveHistory(updatedHistory)
            try repository.saveActiveSession(nextAccumulator)
            history = updatedHistory
            accumulator = nextAccumulator
            currentSession = nextAccumulator.makeRecord(at: date, recoveredOnNextLaunch: false)
            persistenceErrorMessage = nil
            return true
        } catch {
            persistenceErrorMessage = "每日能耗记录保存失败：\(error.localizedDescription)"
            diagnosticLogger.record(
                .energyPersistenceFailed,
                error: error,
                context: ["operation": "rollOverEnergyDay"]
            )
            return false
        }
    }

    private func persistCurrentSession() {
        guard persistenceWritesAllowed, let accumulator else { return }
        do {
            try repository.saveActiveSession(accumulator)
            persistenceErrorMessage = nil
        } catch {
            persistenceErrorMessage = "本次能耗快照保存失败：\(error.localizedDescription)"
            diagnosticLogger.record(
                .energyPersistenceFailed,
                error: error,
                context: ["operation": "saveActiveEnergySession"]
            )
        }
    }

    private func startDisplayUpdates() {
        displayTask?.cancel()
        displayTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self else { return }
                let date = Date()
                guard self.rollOverDayIfNeeded(at: date), let accumulator = self.accumulator else {
                    continue
                }
                var displayAccumulator = accumulator
                if date.timeIntervalSince(displayAccumulator.lastUpdatedAt)
                    >= Self.persistenceCheckpointInterval {
                    displayAccumulator.checkpoint(at: date)
                    self.accumulator = displayAccumulator
                    self.persistCurrentSession()
                }
                self.currentSession = displayAccumulator.makeRecord(
                    at: date,
                    recoveredOnNextLaunch: false
                )
            }
        }
    }
}
