import SwiftUI

struct HistoryDateRange {
    var enabled = false
    var start = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
    var end = Date()
    func interval(calendar: Calendar = .current) -> DateInterval? {
        guard enabled else { return nil }
        let first = calendar.startOfDay(for: start)
        let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end)) ?? first
        return DateInterval(start: first, end: max(first, next))
    }
}

struct HistoryDateControls: View {
    @Binding var range: HistoryDateRange
    var body: some View {
        HStack {
            Toggle("限定日期", isOn: $range.enabled).toggleStyle(.checkbox)
            if range.enabled {
                DatePicker("从", selection: $range.start, displayedComponents: .date)
                DatePicker("至", selection: $range.end, displayedComponents: .date)
            }
        }
    }
}

struct SSHConnectionsView: View {
    @ObservedObject var security: SystemSecurityMonitor
    @State private var state = "all"
    @State private var range = HistoryDateRange()
    @State private var search = ""
    @State private var result = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("状态", selection: $state) {
                    Text("全部").tag("all")
                    ForEach([SSHConnectionRecord.State.active, .ended, .unknown], id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }.frame(maxWidth: 260)
                ScreenGuardSearchInput("搜索账号、来源或连接 ID", text: $search)
            }
            HistoryDateControls(range: $range)
            HStack {
                Text("匹配 \(filtered.count) / 保留 \(security.sshConnections.records.count) 条")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("刷新采样") { security.scanNow(full: false) }.disabled(security.isScanning)
                Button("导出 CSV") { result = HistoryCSV.save(HistoryCSV.connections(filtered), name: "ScreenGuard-SSH.csv") ?? "" }
            }
            if let date = security.sshConnections.checkedAt {
                Text("采样时间：\(NotificationText.timestamp(date))").font(.caption).foregroundStyle(.secondary)
            }
            if filtered.isEmpty { Text("当前筛选无连接记录").foregroundStyle(.secondary) }
            ForEach(filtered.prefix(100)) { record in
                DisclosureGroup {
                    Text(record.summary).font(.caption).textSelection(.enabled)
                    Text("连接 ID：\(record.id)").font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                } label: {
                    HStack {
                        Image(systemName: record.state == .active ? "circle.fill" : "circle")
                            .foregroundStyle(record.state == .active ? Color.green : Color.secondary)
                        Text("\(NotificationText.singleLine(record.authentication.account, limit: 60)) · \(record.authentication.address)")
                        Spacer()
                        Text(record.state.title).foregroundStyle(.secondary)
                    }.font(.caption)
                }
            }
            if filtered.count > 100 { Text("界面显示前 100 条，导出包含全部匹配记录。").font(.caption).foregroundStyle(.secondary) }
            Toggle("长连接提醒", isOn: Binding(get: { security.longSSHReminders.enabled }, set: {
                security.configureLongSSHReminders(enabled: $0, hours: security.longSSHReminders.hours)
            }))
            Stepper("提醒阈值：\(security.longSSHReminders.hours) 小时", value: Binding(
                get: { security.longSSHReminders.hours },
                set: { security.configureLongSSHReminders(enabled: security.longSSHReminders.enabled, hours: $0) }), in: 1...168)
            Text("仅对新鲜采样确认仍连接的记录提醒一次，去重跨重启保存；未知状态不算在线。保留最近 30 天、最多 500 条。连接时长为采样估算，不覆盖缺失日志或漏采的短连接。")
                .font(.caption).foregroundStyle(.secondary)
            if !result.isEmpty { Text(result).font(.caption).textSelection(.enabled) }
        }
    }

    private var filtered: [SSHConnectionRecord] {
        let filter = SSHConnectionFilter(state: SSHConnectionRecord.State(rawValue: state), interval: range.interval(), search: search)
        return security.sshConnections.records.filter(filter.matches).sorted {
            if ($0.state == .active) != ($1.state == .active) { return $0.state == .active }
            return $0.authentication.date > $1.authentication.date
        }
    }
}
