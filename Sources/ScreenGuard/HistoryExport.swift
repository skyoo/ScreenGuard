import AppKit
import Foundation
import UniformTypeIdentifiers

enum HistoryCSV {
    static func cell(_ value: String) -> String {
        // Spreadsheet programs interpret leading whitespace/control characters before formulas.
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        let safe = trimmed.first.map { "=+-@".contains($0) } == true ? "'" + value : value
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
    static func encode(_ rows: [[String]]) -> String { "\u{FEFF}" + rows.map { $0.map(cell).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n" }
    static func events(_ events: [ActivityEvent]) -> String {
        encode([["时间", "类型", "来源", "详情", "账号"]] + events.map {
            [NotificationText.timestamp($0.date), $0.kind.title, $0.source.title, $0.detail ?? "", $0.actor ?? ""]
        })
    }
    static func connections(_ records: [SSHConnectionRecord]) -> String {
        var rows = [["连接ID", "状态", "账号", "来源IP", "来源端口", "认证时间", "最近连接确认", "可确认秒数", "结束观察时间"]]
        for record in records {
            let auth = record.authentication
            let confirmed = record.lastConfirmedAt.map { NotificationText.timestamp($0) } ?? ""
            let seconds = record.lastConfirmedAt.map { String(Int(max(0, $0.timeIntervalSince(auth.date)))) } ?? ""
            let ended = record.endedObservedAt.map { NotificationText.timestamp($0) } ?? ""
            let port = auth.port.map { String($0) } ?? ""
            let row: [String] = [record.id, record.state.title, auth.account, auth.address, port,
                NotificationText.timestamp(auth.date), confirmed, seconds, ended]
            rows.append(row)
        }
        return encode(rows)
    }

    @MainActor static func save(_ text: String, name: String) -> String? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            _ = chmod(url.path, 0o600)
            return "已导出 \(url.lastPathComponent)"
        }
        catch { return "导出失败：\(error.localizedDescription)" }
    }
}

struct HistoryFilter {
    var interval: DateInterval?
    var category: ActivityCategory = .all
    var source: ActivitySource?
    var search = ""
    func matches(_ event: ActivityEvent) -> Bool {
        (interval.map { event.date >= $0.start && event.date < $0.end } ?? true)
            && (category == .all || event.kind.category == category)
            && (source == nil || event.source == source)
            && (search.isEmpty || [event.kind.title, event.detail ?? "", event.actor ?? "", event.source.title]
                .contains { $0.localizedCaseInsensitiveContains(search) })
    }
}

extension SSHConnectionRecord.State {
    var title: String { switch self { case .active: return "采样仍连接"; case .ended: return "已结束"; case .unknown: return "未知" } }
}

struct SSHConnectionFilter {
    var state: SSHConnectionRecord.State?
    var interval: DateInterval?
    var search = ""
    func matches(_ record: SSHConnectionRecord) -> Bool {
        (state == nil || state == record.state)
            && (interval.map { record.authentication.date >= $0.start && record.authentication.date < $0.end } ?? true)
            && (search.isEmpty || [record.authentication.account, record.authentication.address, record.id]
                .contains { $0.localizedCaseInsensitiveContains(search) })
    }
}

struct SSHLongConnectionReminders: Codable {
    var enabled = false
    var hours = 8
    private(set) var alerted: [String: Date] = [:]

    mutating func observe(_ records: [SSHConnectionRecord], at now: Date) -> [SSHConnectionRecord] {
        let retained = Set(records.map(\.id))
        alerted = alerted.filter { retained.contains($0.key) }
        guard enabled else { return [] }
        var result: [SSHConnectionRecord] = []
        for record in records where record.state == .active && alerted[record.id] == nil {
            guard let last = record.lastConfirmedAt, (0...90).contains(now.timeIntervalSince(last)),
                  last.timeIntervalSince(record.authentication.date) >= Double(min(168, max(1, hours))) * 3600 else { continue }
            alerted[record.id] = now
            result.append(record)
        }
        return result
    }
}
