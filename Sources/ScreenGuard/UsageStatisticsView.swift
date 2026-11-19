import Charts
import SwiftUI

private enum UsagePeriod: Int, CaseIterable {
    case today
    case week
    case month

    var title: String {
        switch self {
        case .today: return "今天"
        case .week: return "本周"
        case .month: return "本月"
        }
    }
}

private struct UsageBucket: Identifiable {
    let id: Int
    let label: String
    let seconds: Double
    let showLabel: Bool
}

private enum UsageMetric: String, CaseIterable {
    case interaction, screenOn, observed

    var title: String {
        switch self {
        case .interaction: return "互动"
        case .screenOn: return "亮屏"
        case .observed: return "监测"
        }
    }

    func seconds(in day: UsageDay) -> Double {
        switch self {
        case .interaction: return day.activeSeconds
        case .screenOn: return day.screenOnSeconds
        case .observed: return day.observedSeconds
        }
    }

    func hourlySeconds(in day: UsageDay, hour: Int) -> Double {
        switch self {
        case .interaction: return day.hourlyActiveSeconds[hour]
        case .screenOn: return day.hourlyScreenOnSeconds[hour]
        case .observed: return day.hourlyObservedSeconds[hour]
        }
    }
}

struct UsageStatisticsView: View {
    @ObservedObject var usage: UsageStore
    @ObservedObject var security: SystemSecurityMonitor
    @State private var period: UsagePeriod = .today
    @State private var metric: UsageMetric = .interaction

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
            Picker("时间范围", selection: $period) {
                ForEach(UsagePeriod.allCases, id: \.self) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 300)

            HStack(spacing: 22) {
                metricView("互动时间", UsageStore.formatDuration(total.activeSeconds))
                metricView("亮屏时间", UsageStore.formatDuration(total.screenOnSeconds))
                metricView("监测时长", UsageStore.formatDuration(total.observedSeconds))
            }

            HStack(spacing: 30) {
                metricView("熄屏操作", "\(total.displaySleepCount) 次")
                metricView("锁屏操作", "\(total.lockCount) 次")
            }

            Picker("图表指标", selection: $metric) {
                ForEach(UsageMetric.allCases, id: \.self) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 240)

            if buckets.allSatisfy({ $0.seconds == 0 }) {
                Text("当前指标暂无记录")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 210)
            } else {
                Chart(buckets) { bucket in
                    BarMark(
                        x: .value("时段", bucket.label),
                        y: .value("小时", bucket.seconds / 3600)
                    )
                    .foregroundStyle(Color.accentColor)
                }
                .chartXAxis {
                    AxisMarks(values: buckets.filter(\.showLabel).map(\.label)) {
                        AxisTick()
                        AxisValueLabel()
                    }
                }
                .frame(height: 210)
            }

            HStack {
                Text("互动按键鼠空闲阈值估算；亮屏包含锁屏状态；监测仅计连续采样区间。")
                    .foregroundStyle(.secondary)
                Spacer()
                Text("单位：小时")
                    .foregroundStyle(.secondary)
            }
            .font(.caption)

            if total.legacyMetricsIncomplete {
                Text("历史记录仅含互动时间；亮屏和监测时长从此版本起记录。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            Divider()
            SSHUsageStatisticsView(security: security, kind: period == .today ? .daily : (period == .week ? .weekly : .monthly))

            Divider()
            AppUsageStatisticsView(applications: .shared, kind: period == .today ? .daily : (period == .week ? .weekly : .monthly))

            if let saveError = usage.saveError {
                Text("统计保存失败：\(saveError)")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func metricView(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold))
        }
    }

    private var total: UsageDay {
        var result = UsageDay()
        for date in dates {
            let day = usage.day(on: date)
            result.displaySleepCount += day.displaySleepCount
            result.lockCount += day.lockCount
            result.legacyMetricsIncomplete = result.legacyMetricsIncomplete ||
                (usage.hasRecord(on: date) && day.legacyMetricsIncomplete)
            for hour in 0..<24 {
                result.hourlyActiveSeconds[hour] += day.hourlyActiveSeconds[hour]
                result.hourlyScreenOnSeconds[hour] += day.hourlyScreenOnSeconds[hour]
                result.hourlyObservedSeconds[hour] += day.hourlyObservedSeconds[hour]
            }
        }
        return result
    }

    private var buckets: [UsageBucket] {
        let calendar = reportingCalendar
        if period == .today {
            let day = usage.day(on: Date())
            return (0..<24).map { hour in
                UsageBucket(id: hour, label: String(format: "%02d", hour),
                            seconds: metric.hourlySeconds(in: day, hour: hour), showLabel: hour % 4 == 0)
            }
        }
        return dates.enumerated().map { index, date in
            let label: String
            if period == .week {
                let weekday = calendar.component(.weekday, from: date)
                label = ["日", "一", "二", "三", "四", "五", "六"][weekday - 1]
            } else {
                label = "\(calendar.component(.day, from: date))"
            }
            return UsageBucket(id: index, label: label, seconds: metric.seconds(in: usage.day(on: date)),
                               showLabel: period == .week || index % 5 == 0)
        }
    }

    private var dates: [Date] {
        let calendar = reportingCalendar
        let now = Date()
        if period == .today { return [now] }
        let component: Calendar.Component = period == .week ? .weekOfYear : .month
        guard let interval = calendar.dateInterval(of: component, for: now) else { return [now] }
        let count = period == .week ? 7 : (calendar.range(of: .day, in: .month, for: now)?.count ?? 30)
        return (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: interval.start) }
    }

    private var reportingCalendar: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        return calendar
    }
}
