import Charts
import SwiftUI

struct SSHUsageStatisticsView: View {
    @ObservedObject var security: SystemSecurityMonitor
    let kind: ReportKind

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            content(at: context.date)
        }
    }

    private func content(at now: Date) -> some View {
        let interval = calendar.dateInterval(of: kind.calendarComponent, for: now) ?? DateInterval(start: now, duration: 0)
        let statistics = SSHUsageStatistics(records: security.sshConnections.records, interval: interval, now: now)
        let buckets = statistics.buckets(component: kind == .daily ? .hour : .day, calendar: calendar)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("SSH 连接时长", systemImage: "terminal").font(.headline)
                Spacer()
                Button("刷新采样") { security.scanNow(full: false) }.disabled(security.isScanning)
            }
            HStack(spacing: 24) {
                metric("当前确认连接", security.sshConnections.currentConnectionCount(at: now).map { "\($0) 条" } ?? "未知")
                metric("本周期已确认累计", SSHConnectionRecord.duration(statistics.confirmedSeconds))
                metric("本周期连接记录", "\(statistics.entries.count) 条")
            }
            if statistics.entries.isEmpty {
                Text("当前周期无可用 SSH 连接记录；不代表没有连接。")
                    .foregroundStyle(.secondary)
            } else {
                if statistics.confirmedSeconds > 0 {
                    Chart(buckets) { bucket in
                        BarMark(x: .value("时段", bucket.id, unit: kind == .daily ? .hour : .day),
                                y: .value("累计连接小时", bucket.seconds / 3600))
                            .foregroundStyle(Color.teal)
                    }
                    .chartXAxis {
                        AxisMarks(values: .stride(by: kind == .daily ? .hour : .day, count: kind == .daily ? 4 : (kind == .weekly ? 1 : 5))) {
                            AxisValueLabel(format: kind == .daily ? .dateTime.hour(.twoDigits(amPM: .omitted)) : .dateTime.month().day())
                        }
                    }
                    .frame(height: 160)
                }
                Text("本周期时长前 5 条").font(.subheadline.weight(.medium))
                ForEach(statistics.entries.prefix(5)) { entry in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(NotificationText.singleLine(entry.record.authentication.account, limit: 60)) · \(entry.record.authentication.address)")
                                .textSelection(.enabled)
                            Text(entry.record.state.title + (entry.incomplete ? " · 部分时长未知" : ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(entry.confirmedInterval == nil ? "时长未知" : SSHConnectionRecord.duration(entry.seconds))
                            .monospacedDigit()
                    }
                }
            }
            if statistics.incompleteCount > 0 {
                Text("\(statistics.incompleteCount) 条记录存在未确认时长，仅累计已有确认区间。")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let checked = security.sshConnections.checkedAt {
                Text("最近采样：\(NotificationText.timestamp(checked))").font(.caption).foregroundStyle(.secondary)
            }
            Text("随上方今天／本周／本月切换，跨日连接按时段分配。累计从认证通过算到最近确认，多条同时连接分别相加；不是远程操作时间。结束后的未确认尾段不计入。保留最近 30 天、最多 500 条，本月可能不完整；明细与导出在“系统安全 → SSH 会话与连接时长”。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
        }
    }

    private var calendar: Calendar { var value = Calendar.current; value.firstWeekday = 2; return value }
}
