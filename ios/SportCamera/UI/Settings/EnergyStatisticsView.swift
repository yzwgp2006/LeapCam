import Charts
import SwiftUI

struct EnergyStatisticsView: View {
    @EnvironmentObject private var energySessionMonitor: EnergySessionMonitor
    private let quietBg = Color(red: 0.027, green: 0.051, blue: 0.071)
    private let quietSurface = Color(red: 0.055, green: 0.090, blue: 0.122)

    var body: some View {
        List {
            if let currentSession = energySessionMonitor.currentSession {
                EnergySessionHero(record: currentSession, isCurrent: true)
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)

                EnergyBatteryChartSection(record: currentSession)

                Section("今日使用构成") {
                    EnergySessionMetrics(record: currentSession)
                }
                .listRowBackground(quietSurface)
            } else {
                ContentUnavailableView(
                    "暂无本次统计",
                    systemImage: "bolt.slash",
                    description: Text("App 完成启动后会自动开始统计。")
                )
                .listRowBackground(quietSurface)
            }

            Section("最近会话") {
                if energySessionMonitor.history.isEmpty {
                    Text("跨过午夜后，前一天的使用会自动归档。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(energySessionMonitor.history) { record in
                        NavigationLink {
                            EnergySessionDetailView(record: record)
                        } label: {
                            EnergyHistoryRow(record: record)
                        }
                    }
                }
            }
            .listRowBackground(quietSurface)

            Section("数据说明") {
                Text("统计来自 iOS 提供的设备电量百分比和状态变化，不代表 SportCamera 独占的瓦时、毫安时或耗电速率。其他 App 与系统活动也可能影响结果。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("电量通知最多约每分钟更新一次，短时间使用可能显示“少于 1 个百分点”。充电与未充电区间分别统计。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("升级前产生的跨日会话按日期范围显示，历史总量不会估算拆分；新版从安装后按自然日归档。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(quietSurface)

            if let errorMessage = energySessionMonitor.persistenceErrorMessage {
                Section("数据异常") {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                .listRowBackground(quietSurface)
            }
        }
        .scrollContentBackground(.hidden)
        .background(quietBg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .navigationTitle("能耗统计")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(quietBg, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
    }
}

private struct EnergySessionDetailView: View {
    let record: EnergySessionRecord
    private let quietBg = Color(red: 0.027, green: 0.051, blue: 0.071)
    private let quietSurface = Color(red: 0.055, green: 0.090, blue: 0.122)

    var body: some View {
        List {
            EnergySessionHero(record: record, isCurrent: false)
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)
            EnergyBatteryChartSection(record: record)
            Section("使用构成") {
                EnergySessionMetrics(record: record)
            }
            .listRowBackground(quietSurface)
        }
        .scrollContentBackground(.hidden)
        .background(quietBg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .navigationTitle(EnergyDisplay.dateRange(record))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(quietBg, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
    }
}

private struct EnergySessionHero: View {
    let record: EnergySessionRecord
    let isCurrent: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(isCurrent ? "今日统计" : "历史记录", systemImage: "bolt.fill")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Text(isCurrent ? "统计中" : EnergyDisplay.timeRange(record))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.72))
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("可观测耗电")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                Text(EnergyDisplay.observedDrop(record))
                    .font(.system(size: 32, weight: .bold, design: .rounded))
            }

            HStack(spacing: 22) {
                EnergyHeroMetric(title: "开始电量", value: EnergyDisplay.battery(record.startBatteryLevel))
                EnergyHeroMetric(title: isCurrent ? "当前电量" : "结束电量", value: EnergyDisplay.battery(record.endBatteryLevel))
                EnergyHeroMetric(title: "活跃时长", value: EnergyDisplay.duration(record.foregroundDuration))
            }
        }
        .foregroundStyle(.white)
        .padding(18)
        .background {
            LinearGradient(
                colors: [
                    Color(red: 0.02, green: 0.20, blue: 0.24),
                    Color(red: 0.05, green: 0.42, blue: 0.38)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }
}

private struct EnergyHeroMetric: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.64))
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
        }
    }
}

private struct EnergyBatteryChartSection: View {
    let record: EnergySessionRecord

    private var measuredSamples: [EnergyBatterySample] {
        record.batterySamples.filter { $0.batteryLevel != nil }
    }

    private var chartDomain: ClosedRange<Int> {
        let levels = measuredSamples.compactMap(\.batteryLevel)
        guard let minimum = levels.min(), let maximum = levels.max() else { return 0...100 }
        return max(0, minimum - 5)...min(100, maximum + 5)
    }

    var body: some View {
        Section("电量曲线") {
            if measuredSamples.count >= 2 {
                Chart(measuredSamples) { sample in
                    if let batteryLevel = sample.batteryLevel {
                        AreaMark(
                            x: .value("时间", sample.timestamp),
                            yStart: .value("下界", chartDomain.lowerBound),
                            yEnd: .value("电量", batteryLevel)
                        )
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color(red: 0.306, green: 0.878, blue: 0.776).opacity(0.30), Color(red: 0.306, green: 0.878, blue: 0.776).opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        LineMark(
                            x: .value("时间", sample.timestamp),
                            y: .value("电量", batteryLevel)
                        )
                        .foregroundStyle(Color(red: 0.306, green: 0.878, blue: 0.776))
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    }
                }
                .chartYScale(domain: chartDomain)
                .chartYAxis {
                    AxisMarks(position: .leading) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let level = value.as(Int.self) {
                                Text("\(level)%")
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.hour().minute())
                    }
                }
                .frame(height: 190)
                .padding(.vertical, 6)
            } else {
                Text("至少获得两次系统电量采样后显示曲线。")
                    .foregroundStyle(.secondary)
            }
        }
        .listRowBackground(Color(red: 0.055, green: 0.090, blue: 0.122))
    }
}

private struct EnergySessionMetrics: View {
    let record: EnergySessionRecord

    var body: some View {
        LabeledContent("相机页面", value: EnergyDisplay.duration(record.cameraDuration))
        LabeledContent("实际录像", value: EnergyDisplay.duration(record.recordingDuration))
        LabeledContent("使用电池", value: EnergyDisplay.duration(record.unpluggedDuration))
        LabeledContent("连接电源", value: EnergyDisplay.duration(record.chargingDuration))
        LabeledContent("充电增加", value: EnergyDisplay.chargingGain(record))
        LabeledContent("最高温度状态", value: record.highestThermalState.title)
        if record.seriousThermalDuration > 0 {
            LabeledContent("温度较高", value: EnergyDisplay.duration(record.seriousThermalDuration))
        }
        if record.criticalThermalDuration > 0 {
            LabeledContent("温度过高", value: EnergyDisplay.duration(record.criticalThermalDuration))
        }
        if record.lowPowerModeDuration > 0 {
            LabeledContent("低电量模式", value: EnergyDisplay.duration(record.lowPowerModeDuration))
        }
    }
}

private struct EnergyHistoryRow: View {
    let record: EnergySessionRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(EnergyDisplay.dateRange(record))
                    .font(.headline)
                Spacer()
                Text(EnergyDisplay.observedDrop(record))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(.teal)
            }
            HStack(spacing: 12) {
                Label(EnergyDisplay.duration(record.foregroundDuration), systemImage: "clock")
                Text("\(EnergyDisplay.battery(record.startBatteryLevel)) → \(EnergyDisplay.battery(record.endBatteryLevel))")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
}

private enum EnergyDisplay {
    static func observedDrop(_ record: EnergySessionRecord) -> String {
        guard record.startBatteryLevel != nil || record.endBatteryLevel != nil else { return "不可用" }
        if record.observedBatteryDrop > 0 {
            return "下降 \(record.observedBatteryDrop) 个百分点"
        }
        if record.unpluggedDuration > 0 {
            return "少于 1 个百分点"
        }
        return "未使用电池"
    }

    static func chargingGain(_ record: EnergySessionRecord) -> String {
        record.observedChargingGain > 0 ? "增加 \(record.observedChargingGain) 个百分点" : "无可观测增加"
    }

    static func battery(_ level: Int?) -> String {
        level.map { "\($0)%" } ?? "不可用"
    }

    static func duration(_ duration: TimeInterval) -> String {
        let totalSeconds = max(0, Int(duration.rounded()))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 { return "\(hours)小时\(minutes)分" }
        if minutes > 0 { return "\(minutes)分\(seconds)秒" }
        return "\(seconds)秒"
    }

    static func date(_ date: Date) -> String {
        date.formatted(.dateTime.month().day().hour().minute())
    }

    /// 旧版跨日会话显示完整日期范围；自然日记录仍只显示当天。
    static func dateRange(_ record: EnergySessionRecord) -> String {
        let effectiveEndDate = record.endedAt > record.startedAt
            ? record.endedAt.addingTimeInterval(-0.001)
            : record.endedAt
        guard !Calendar.autoupdatingCurrent.isDate(record.startedAt, inSameDayAs: effectiveEndDate) else {
            return date(record.startedAt)
        }
        let start = record.startedAt.formatted(.dateTime.month().day())
        let end = record.endedAt.formatted(.dateTime.month().day())
        return "\(start) - \(end)"
    }

    static func timeRange(_ record: EnergySessionRecord) -> String {
        let sameDay = Calendar.autoupdatingCurrent.isDate(record.startedAt, inSameDayAs: record.endedAt)
        let style = sameDay
            ? Date.FormatStyle.dateTime.hour().minute()
            : Date.FormatStyle.dateTime.month().day().hour().minute()
        let start = record.startedAt.formatted(style)
        let end = record.endedAt.formatted(style)
        return "\(start)–\(end)"
    }
}

#Preview {
    let appState = AppState()
    NavigationStack {
        EnergyStatisticsView()
            .environmentObject(appState.energySessionMonitor)
    }
}
