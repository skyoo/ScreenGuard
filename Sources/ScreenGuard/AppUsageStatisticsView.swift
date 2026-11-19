import Charts
import SwiftUI

struct AppUsageStatisticsView: View {
    @ObservedObject var applications: AppUsageStore
    let kind: ReportKind
    @State private var exclusionDraft = ""
    @State private var result = ""
    @State private var selected = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("每应用前台互动").font(.headline)
            Toggle("采集前台应用使用时长", isOn: Binding(get: { applications.enabled }, set: { value in
                applications.setEnabled(value)
                ActivityLogStore.shared.record(.configurationChanged, source: .menu, detail: value ? "前台应用时长采集已开启" : "前台应用时长采集已关闭，历史保留")
            }))
            Text("默认不采集。启用后仅保存应用名、Bundle ID 和互动估算秒数；不读取窗口标题、网页、按键或截图。排除列表仅停止后续采样，历史保留；统计保留最近 90 个自然日。")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("排除应用") {
                ScreenGuardTextInput("每行或用逗号分隔完整 Bundle ID", text: $exclusionDraft, axis: .vertical).lineLimit(2...5)
                Button("保存排除列表") {
                    if let error = applications.setExclusions(exclusionDraft) { result = error }
                    else {
                        result = "排除列表已保存"
                        ActivityLogStore.shared.record(.configurationChanged, source: .menu, detail: "应用时长排除列表已更新")
                    }
                }
                if !result.isEmpty { Text(result).font(.caption) }
            }
            if let error = applications.saveError { Text(error).font(.caption).foregroundStyle(.red) }
            if rankings.isEmpty {
                Text(applications.enabled ? "当前周期暂无应用互动记录" : "采集未开启，当前周期无保留记录").foregroundStyle(.secondary)
            } else {
                Text("\(kind.title)范围 · 前台互动合计：\(UsageStore.formatDuration(rankings.reduce(0) { $0 + $1.seconds }))")
                    .font(.subheadline.weight(.medium))
                ForEach(rankings.prefix(10)) { row in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.application.name)
                            Text(row.id).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        Spacer()
                        Text(UsageStore.formatDuration(row.seconds)).monospacedDigit()
                    }
                }
                Picker("趋势应用", selection: Binding(get: { selectedRow?.id ?? "" }, set: { selected = $0 })) {
                    ForEach(rankings) { Text($0.application.name).tag($0.id) }
                }
                Chart(trend, id: \.label) { bucket in
                    BarMark(x: .value("时段", bucket.label), y: .value("分钟", bucket.seconds / 60))
                }.frame(height: 160)
                Text(kind == .daily ? "小时趋势 · 单位：分钟" : "每日趋势 · 单位：分钟").font(.caption).foregroundStyle(.secondary)
            }
            Text("应用互动只计相邻两次均满足互动条件的短采样，可能比整体互动估算更少；不会补造启用前或采样缺口的历史。周期报告附前 5 名；钉钉可查询“应用日报/应用周报/应用月报”。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { exclusionDraft = applications.excludedBundleIDs.sorted().joined(separator: "\n") }
    }

    private var calendar: Calendar { var value = Calendar.current; value.firstWeekday = 2; return value }
    private var interval: DateInterval { calendar.dateInterval(of: kind.calendarComponent, for: Date()) ?? DateInterval(start: Date(), duration: 0) }
    private var rankings: [AppUsageRanking] { applications.rankings(in: interval) }
    private var selectedRow: AppUsageRanking? { rankings.first { $0.id == selected } ?? rankings.first }
    private var trend: [(label: String, seconds: Double)] {
        guard let row = selectedRow else { return [] }
        if kind == .daily { return applications.hourlySeconds(bundleID: row.id, on: Date()).enumerated().map { (String(format: "%02d", $0.offset), $0.element) } }
        var values: [(String, Double)] = [], date = interval.start
        let formatter = DateFormatter(); formatter.dateFormat = "MM-dd"
        while date < interval.end {
            values.append((formatter.string(from: date), applications.seconds(bundleID: row.id, on: date)))
            guard let next = calendar.date(byAdding: .day, value: 1, to: date), next > date else { break }
            date = next
        }
        return values
    }
}
