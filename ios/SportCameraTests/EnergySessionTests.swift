import Foundation
import XCTest
@testable import SportCamera

@MainActor
final class EnergySessionTests: XCTestCase {
    /// 验证未充电下降和充电增加分别累计，状态切换本身不计入变化。
    func testAccumulatorSeparatesDischargeAndChargingGain() {
        let start = Date(timeIntervalSince1970: 1_000)
        var accumulator = EnergySessionAccumulator(
            startedAt: start,
            initialPower: power(at: start, level: 80, connection: .unplugged),
            isForeground: true,
            isCameraVisible: true,
            isRecording: false
        )

        accumulator.applyPowerSnapshot(
            power(at: start.addingTimeInterval(60), level: 79, connection: .unplugged)
        )
        accumulator.applyPowerSnapshot(
            power(at: start.addingTimeInterval(120), level: 79, connection: .charging)
        )
        accumulator.applyPowerSnapshot(
            power(at: start.addingTimeInterval(180), level: 81, connection: .charging)
        )

        let record = accumulator.makeRecord(
            at: start.addingTimeInterval(180),
            recoveredOnNextLaunch: false
        )
        XCTAssertEqual(record.observedBatteryDrop, 1)
        XCTAssertEqual(record.observedChargingGain, 2)
        XCTAssertEqual(record.unpluggedDuration, 120, accuracy: 0.01)
        XCTAssertEqual(record.chargingDuration, 60, accuracy: 0.01)
        XCTAssertEqual(record.cameraDuration, 180, accuracy: 0.01)
    }

    /// 验证后台不累计时长或耗电，回前台后的第一条电量只作为新基线。
    func testBackgroundPausesSessionAndResetsBatteryBaseline() {
        let start = Date(timeIntervalSince1970: 2_000)
        var accumulator = EnergySessionAccumulator(
            startedAt: start,
            initialPower: power(at: start, level: 70, connection: .unplugged),
            isForeground: true,
            isCameraVisible: true,
            isRecording: true
        )

        accumulator.setForeground(
            false,
            at: start.addingTimeInterval(60),
            power: power(at: start.addingTimeInterval(60), level: 70, connection: .unplugged)
        )
        accumulator.applyPowerSnapshot(
            power(at: start.addingTimeInterval(120), level: 65, connection: .unplugged)
        )
        accumulator.setForeground(
            true,
            at: start.addingTimeInterval(180),
            power: power(at: start.addingTimeInterval(180), level: 65, connection: .unplugged)
        )
        accumulator.applyPowerSnapshot(
            power(at: start.addingTimeInterval(240), level: 64, connection: .unplugged)
        )

        let record = accumulator.makeRecord(
            at: start.addingTimeInterval(240),
            recoveredOnNextLaunch: false
        )
        XCTAssertEqual(record.foregroundDuration, 120, accuracy: 0.01)
        XCTAssertEqual(record.cameraDuration, 120, accuracy: 0.01)
        XCTAssertEqual(record.recordingDuration, 120, accuracy: 0.01)
        XCTAssertEqual(record.observedBatteryDrop, 1)
    }

    /// 验证周期检查点会把尚未发生状态变化的前台时长写入可持久化累计器。
    func testAccumulatorCheckpointPersistsElapsedForegroundDuration() throws {
        let resources = makeTemporaryResources()
        defer { resources.cleanup() }
        let start = Date(timeIntervalSince1970: 2_500)
        var accumulator = EnergySessionAccumulator(
            startedAt: start,
            initialPower: power(at: start, level: 65, connection: .unplugged),
            isForeground: true,
            isCameraVisible: true,
            isRecording: true
        )

        accumulator.checkpoint(at: start.addingTimeInterval(60))
        try resources.repository.saveActiveSession(accumulator)

        let restored = try XCTUnwrap(resources.repository.loadActiveSession())
        let record = restored.makeRecord(
            at: restored.lastUpdatedAt,
            recoveredOnNextLaunch: true
        )
        XCTAssertEqual(record.foregroundDuration, 60, accuracy: 0.01)
        XCTAssertEqual(record.cameraDuration, 60, accuracy: 0.01)
        XCTAssertEqual(record.recordingDuration, 60, accuracy: 0.01)
    }

    /// 验证下次启动会把上次活动快照归档为最近历史。
    func testMonitorRecoversPreviousActiveSession() throws {
        let resources = makeTemporaryResources()
        defer { resources.cleanup() }
        let start = Date(timeIntervalSince1970: 3_000)
        let previous = EnergySessionAccumulator(
            startedAt: start,
            initialPower: power(at: start, level: 60, connection: .unplugged),
            isForeground: true,
            isCameraVisible: true,
            isRecording: false
        )
        try resources.repository.saveActiveSession(previous)

        let monitor = EnergySessionMonitor(
            repository: resources.repository,
            userDefaults: resources.userDefaults
        )
        monitor.start(
            initialPower: power(at: start.addingTimeInterval(600), level: 58, connection: .unplugged),
            isForeground: true,
            isCameraVisible: true,
            isRecording: false,
            at: start.addingTimeInterval(600)
        )

        XCTAssertEqual(monitor.history.count, 1)
        XCTAssertEqual(monitor.history.first?.id, previous.id)
        XCTAssertEqual(monitor.history.first?.recoveredOnNextLaunch, true)
    }

    /// 验证历史上限调低后立即持久化裁剪最旧记录。
    func testHistoryLimitImmediatelyTrimsOldestRecords() throws {
        let resources = makeTemporaryResources()
        defer { resources.cleanup() }
        let start = Date(timeIntervalSince1970: 4_000)
        let records = (0..<12).map { index in
            let date = start.addingTimeInterval(TimeInterval(index * 60))
            let accumulator = EnergySessionAccumulator(
                startedAt: date,
                initialPower: power(at: date, level: 90 - index, connection: .unplugged),
                isForeground: false,
                isCameraVisible: false,
                isRecording: false
            )
            return accumulator.makeRecord(at: date, recoveredOnNextLaunch: true)
        }.reversed()
        try resources.repository.saveHistory(Array(records))

        let monitor = EnergySessionMonitor(
            repository: resources.repository,
            userDefaults: resources.userDefaults
        )
        monitor.setHistoryLimit(5)

        XCTAssertEqual(monitor.historyLimit, 5)
        XCTAssertEqual(monitor.history.count, 5)
        XCTAssertEqual(try resources.repository.loadHistory().count, 5)
    }

    /// 验证前台连续运行跨过午夜时，前一天立即归档且当天从午夜重新累计。
    func testMonitorSplitsForegroundUsageAtLocalMidnight() throws {
        let resources = makeTemporaryResources()
        defer { resources.cleanup() }
        let calendar = utcCalendar()
        let start = date(2026, 9, 4, 23, 50, calendar: calendar)
        let midnight = date(2026, 9, 5, 0, 0, calendar: calendar)
        let updateDate = date(2026, 9, 5, 0, 10, calendar: calendar)
        let monitor = EnergySessionMonitor(
            repository: resources.repository,
            userDefaults: resources.userDefaults,
            calendar: calendar
        )

        monitor.start(
            initialPower: power(at: start, level: 80, connection: .unplugged),
            isForeground: true,
            isCameraVisible: true,
            isRecording: false,
            at: start
        )
        monitor.recordPowerSnapshot(
            power(at: updateDate, level: 79, connection: .unplugged)
        )

        let previousDay = try XCTUnwrap(monitor.history.first)
        let currentDay = try XCTUnwrap(monitor.currentSession)
        XCTAssertEqual(monitor.history.count, 1)
        XCTAssertEqual(previousDay.startedAt, start)
        XCTAssertEqual(previousDay.endedAt, midnight)
        XCTAssertEqual(previousDay.foregroundDuration, 10 * 60, accuracy: 0.01)
        XCTAssertEqual(currentDay.startedAt, midnight)
        XCTAssertEqual(currentDay.foregroundDuration, 10 * 60, accuracy: 0.01)
        XCTAssertEqual(try resources.repository.loadActiveSession()?.startedAt, midnight)
    }

    /// 验证 App 在后台跨过完整自然日时，不生成没有前台使用的空白日期记录。
    func testMonitorSkipsUnusedDaysWhileBackgrounded() throws {
        let resources = makeTemporaryResources()
        defer { resources.cleanup() }
        let calendar = utcCalendar()
        let start = date(2026, 9, 4, 23, 0, calendar: calendar)
        let backgroundDate = date(2026, 9, 4, 23, 30, calendar: calendar)
        let resumeDate = date(2026, 9, 6, 9, 0, calendar: calendar)
        let monitor = EnergySessionMonitor(
            repository: resources.repository,
            userDefaults: resources.userDefaults,
            calendar: calendar
        )

        monitor.start(
            initialPower: power(at: start, level: 80, connection: .unplugged),
            isForeground: true,
            isCameraVisible: true,
            isRecording: false,
            at: start
        )
        monitor.updateForeground(
            false,
            power: power(at: backgroundDate, level: 80, connection: .unplugged),
            at: backgroundDate
        )
        monitor.updateForeground(
            true,
            power: power(at: resumeDate, level: 78, connection: .unplugged),
            at: resumeDate
        )

        let previousDay = try XCTUnwrap(monitor.history.first)
        let currentDay = try XCTUnwrap(monitor.currentSession)
        XCTAssertEqual(monitor.history.count, 1)
        XCTAssertEqual(previousDay.foregroundDuration, 30 * 60, accuracy: 0.01)
        XCTAssertEqual(currentDay.startedAt, resumeDate)
        XCTAssertEqual(currentDay.foregroundDuration, 0, accuracy: 0.01)
    }

    private func power(
        at date: Date,
        level: Int?,
        connection: PowerConnectionState,
        thermal: EnergyThermalState = .nominal,
        lowPowerMode: Bool = false
    ) -> DevicePowerSnapshot {
        DevicePowerSnapshot(
            measuredAt: date,
            batteryLevel: level,
            connectionState: connection,
            thermalState: thermal,
            isLowPowerModeEnabled: lowPowerMode
        )
    }

    private func makeTemporaryResources() -> TemporaryEnergyResources {
        let identifier = UUID().uuidString
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(identifier, isDirectory: true)
        let suiteName = "EnergySessionTests.\(identifier)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        userDefaults.removePersistentDomain(forName: suiteName)
        return TemporaryEnergyResources(
            root: root,
            suiteName: suiteName,
            userDefaults: userDefaults,
            repository: EnergySessionRepository(rootDirectory: root)
        )
    }

    /// 创建固定 UTC 日历，确保跨日测试不依赖执行机器时区。
    private func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    /// 使用指定日历构造稳定的测试时间。
    private func date(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        _ hour: Int,
        _ minute: Int,
        calendar: Calendar
    ) -> Date {
        calendar.date(
            from: DateComponents(
                year: year,
                month: month,
                day: day,
                hour: hour,
                minute: minute
            )
        )!
    }
}

@MainActor
private struct TemporaryEnergyResources {
    let root: URL
    let suiteName: String
    let userDefaults: UserDefaults
    let repository: EnergySessionRepository

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
        userDefaults.removePersistentDomain(forName: suiteName)
    }
}
