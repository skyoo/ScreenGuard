import SwiftUI

struct ActivityTimelineView: View {
    @ObservedObject var activity: ActivityLogStore
    @State private var category: ActivityCategory = .all
    @State private var source = "all"
    @State private var search = ""
    @State private var range = HistoryDateRange()
    @State private var exportResult = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("事件类型", selection: $category) {
                    ForEach(ActivityCategory.allCases, id: \.self) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .frame(minWidth: 340)
                Spacer()
                Text("90 天 / 最多 2000 条")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Picker("来源", selection: $source) {
                        Text("全部来源").tag("all")
                        ForEach(ActivitySource.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                    }.frame(width: 180)
                    ScreenGuardSearchInput("搜索事件、详情或账号", text: $search)
                    Button("导出 CSV") { exportResult = HistoryCSV.save(HistoryCSV.events(filteredEvents), name: "ScreenGuard-events.csv") ?? "" }
                }
                HistoryDateControls(range: $range)
                Text("匹配 \(filteredEvents.count) 条\(exportResult.isEmpty ? "" : " · " + exportResult)").font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 20)

            if filteredEvents.isEmpty {
                Label("暂无事件", systemImage: "clock")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(groupedEvents, id: \.date) { group in
                        Section(group.date.formatted(date: .abbreviated, time: .omitted)) {
                            ForEach(group.events) { event in
                                HStack(spacing: 12) {
                                    Image(systemName: event.kind.symbol)
                                        .frame(width: 22)
                                        .foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(event.kind.title)
                                        if let detail = event.detail ?? event.actor {
                                            Text([detail, event.detail == nil ? nil : event.actor]
                                                .compactMap { $0 }.joined(separator: " · "))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Text(event.source.title)
                                        .foregroundStyle(.secondary)
                                    Text(event.date.formatted(date: .omitted, time: .standard))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                                .font(.subheadline)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }

            if let saveError = activity.saveError {
                Text("事件保存失败：\(saveError)")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 20)
            }
            Text("会话事件仅覆盖当前用户且 ScreenGuard 正在运行的时间。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
        }
    }

    private var filteredEvents: [ActivityEvent] {
        let filter = HistoryFilter(interval: range.interval(), category: category, source: ActivitySource(rawValue: source), search: search)
        return activity.events.filter(filter.matches)
    }

    private var groupedEvents: [(date: Date, events: [ActivityEvent])] {
        let groups = Dictionary(grouping: filteredEvents) {
            Calendar.current.startOfDay(for: $0.date)
        }
        return groups.keys.sorted(by: >).map { ($0, groups[$0] ?? []) }
    }
}
