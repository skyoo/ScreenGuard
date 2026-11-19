import Combine
import Foundation

struct TrackedApplication: Codable, Equatable {
    let bundleID: String
    let name: String
    var valid: Bool {
        !bundleID.isEmpty && bundleID.count <= 255 && bundleID.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
}

struct AppUsageEntry: Codable {
    var application: TrackedApplication
    var hourlySeconds = [Double](repeating: 0, count: 24)
    var seconds: Double { hourlySeconds.reduce(0, +) }
}

struct AppUsageRanking: Identifiable {
    let application: TrackedApplication
    let seconds: Double
    var id: String { application.bundleID }
}

// Called on the UI thread, matching UsageStore. No global input hooks or window inspection.
final class AppUsageStore: ObservableObject {
    static let shared = AppUsageStore()
    @Published private(set) var enabled: Bool
    @Published private(set) var excludedBundleIDs: Set<String>
    @Published private(set) var days: [String: [String: AppUsageEntry]] = [:]
    @Published private(set) var saveError: String?
    private let defaults: UserDefaults
    private let calendar: Calendar
    private let fileURL: URL?
    private var loadingFailed = false
    private var previous: (date: Date, application: TrackedApplication?, active: Bool)?
    private var dirty = false
    private var lastSavedAt = Date.distantPast
    private struct Archive: Codable { var version = 1; var days: [String: [String: AppUsageEntry]] }

    init(defaults: UserDefaults = .standard, fileURL: URL? = AppUsageStore.defaultFileURL,
         calendar: Calendar = .current, now: Date = Date()) {
        self.defaults = defaults; self.fileURL = fileURL; self.calendar = calendar
        enabled = defaults.bool(forKey: "screenGuard.appUsage.enabled")
        excludedBundleIDs = Set(defaults.stringArray(forKey: "screenGuard.appUsage.excluded") ?? [])
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            do {
                let data = try Data(contentsOf: fileURL)
                guard data.count <= 32 * 1_048_576 else { throw NotificationSetupError(message: "统计文件超过读取上限") }
                let archive = try JSONDecoder().decode(Archive.self, from: data)
                guard archive.version == 1, archive.days.allSatisfy({ key, entries in
                    Self.date(key, calendar: calendar) != nil && entries.allSatisfy { bundle, entry in
                        bundle == entry.application.bundleID && entry.application.valid && entry.hourlySeconds.count == 24
                            && entry.hourlySeconds.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 90_000 }
                    }
                }) else { throw NotificationSetupError(message: "统计格式或时长无效") }
                days = archive.days
                prune(now: now)
                flush()
            } catch {
                loadingFailed = true
                saveError = "应用统计读取失败，已保留原文件并停止覆盖：\(error.localizedDescription)"
            }
        }
    }

    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        previous = nil; enabled = value
        defaults.set(value, forKey: "screenGuard.appUsage.enabled")
        flush()
    }

    @discardableResult
    func setExclusions(_ text: String) -> String? {
        let tokens = text.components(separatedBy: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，;；"))).filter { !$0.isEmpty }
        guard tokens.count <= 500, tokens.allSatisfy({ token in
            !token.isEmpty && token.count <= 255 && token.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0)) }
        }) else { return "请输入最多 500 个完整 Bundle ID，使用空格、逗号或换行分隔" }
        previous = nil; excludedBundleIDs = Set(tokens)
        defaults.set(excludedBundleIDs.sorted(), forKey: "screenGuard.appUsage.excluded")
        return nil
    }

    func sample(at date: Date = Date(), application: TrackedApplication?, active: Bool) {
        guard enabled, !loadingFailed else { previous = nil; return }
        let identity = application.flatMap { $0.valid && !excludedBundleIDs.contains($0.bundleID) ? $0 : nil }
        let eligible = active && identity != nil
        if let prior = previous {
            let elapsed = date.timeIntervalSince(prior.date)
            // Both ends must be eligible; unknown/locked/idle intervals are not assigned to an app.
            if elapsed > 0 && elapsed <= 10, prior.active, eligible, let app = prior.application {
                add(app, from: prior.date, to: date)
            }
        }
        previous = (date, identity, eligible)
        prune(now: date)
        if date.timeIntervalSince(lastSavedAt) >= 30 { flush() }
    }

    func interrupt() { previous = nil; flush() }
    func finish() { interrupt() }

    func rankings(in interval: DateInterval) -> [AppUsageRanking] {
        var totals: [String: AppUsageRanking] = [:]
        for (key, entries) in days {
            guard let date = Self.date(key, calendar: calendar), let day = calendar.dateInterval(of: .day, for: date),
                  day.start < interval.end && day.end > interval.start else { continue }
            for (id, entry) in entries where entry.seconds > 0 {
                totals[id] = AppUsageRanking(application: entry.application, seconds: (totals[id]?.seconds ?? 0) + entry.seconds)
            }
        }
        return totals.values.sorted { $0.seconds == $1.seconds ? $0.id < $1.id : $0.seconds > $1.seconds }
    }

    func hourlySeconds(bundleID: String, on date: Date) -> [Double] { days[dayKey(date)]?[bundleID]?.hourlySeconds ?? [Double](repeating: 0, count: 24) }
    func seconds(bundleID: String, on date: Date) -> Double { days[dayKey(date)]?[bundleID]?.seconds ?? 0 }

    func report(in interval: DateInterval, title: String = "应用互动排行") -> String {
        let rows = rankings(in: interval)
        var lines = [title]
        if let saveError { lines.append(saveError) }
        if rows.isEmpty { lines.append(enabled ? "当前周期暂无已采集的应用互动记录" : "应用采集未开启，当前周期无保留记录") }
        else {
            lines.append("前台互动合计：\(UsageStore.formatDuration(rows.reduce(0) { $0 + $1.seconds }))")
            lines += rows.prefix(5).enumerated().map { "\($0.offset + 1). \(NotificationText.singleLine($0.element.application.name, limit: 80))：\(UsageStore.formatDuration($0.element.seconds))" }
        }
        lines.append("仅统计启用采集后、未排除应用的前台互动估算；空闲、锁屏、睡眠和采样缺口不补算。\(enabled ? "" : "采集当前已关闭，以上为保留历史。")")
        return lines.joined(separator: "\n")
    }

    func currentReport(kind: ReportKind, now: Date = Date()) -> String {
        var calendar = calendar; calendar.firstWeekday = 2
        guard let interval = calendar.dateInterval(of: kind.calendarComponent, for: now) else { return "无法计算应用报告周期" }
        return report(in: interval, title: "应用\(kind.title) · 截至 \(NotificationText.timestamp(now))")
    }

    func flush() {
        guard dirty, !loadingFailed, let fileURL else { return }
        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            _ = chmod(directory.path, 0o700)
            try JSONEncoder().encode(Archive(days: days)).write(to: fileURL, options: .atomic)
            _ = chmod(fileURL.path, 0o600)
            dirty = false; lastSavedAt = Date(); saveError = nil
        } catch { saveError = "应用统计保存失败：\(error.localizedDescription)" }
    }

    private func add(_ app: TrackedApplication, from start: Date, to end: Date) {
        var cursor = start
        while cursor < end {
            guard let hour = calendar.dateInterval(of: .hour, for: cursor) else { break }
            let next = min(end, hour.end)
            guard next > cursor else { break }
            let key = dayKey(cursor), index = calendar.component(.hour, from: cursor)
            var apps = days[key, default: [:]]
            var entry = apps[app.bundleID, default: AppUsageEntry(application: app)]
            entry.application = TrackedApplication(bundleID: app.bundleID, name: NotificationText.singleLine(app.name, limit: 120))
            entry.hourlySeconds[index] += next.timeIntervalSince(cursor)
            apps[app.bundleID] = entry; days[key] = apps
            dirty = true; cursor = next
        }
    }

    private func prune(now: Date) {
        guard let cutoff = calendar.date(byAdding: .day, value: -89, to: calendar.startOfDay(for: now)) else { return }
        let kept = days.filter { key, _ in Self.date(key, calendar: calendar).map { $0 >= cutoff } ?? false }
        if kept.count != days.count { days = kept; dirty = true }
    }
    private func dayKey(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
    private static func date(_ key: String, calendar: Calendar) -> Date? {
        let fields = key.split(separator: "-")
        guard fields.count == 3, fields[0].count == 4, fields[1].count == 2, fields[2].count == 2,
              let year = Int(fields[0]), let month = Int(fields[1]), let day = Int(fields[2]),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return parts.year == year && parts.month == month && parts.day == day ? date : nil
    }
    private static var defaultFileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ScreenGuard", isDirectory: true).appendingPathComponent("app-usage.json")
    }
}
