import Foundation

enum ReportKind: String, CaseIterable {
    case daily
    case weekly
    case monthly

    var title: String {
        switch self {
        case .daily: return "日报"
        case .weekly: return "周报"
        case .monthly: return "月报"
        }
    }

    var settingKey: String { "screenGuard.report.\(rawValue)" }
    var sentKey: String { "screenGuard.report.last.\(rawValue)" }

    var calendarComponent: Calendar.Component {
        switch self {
        case .daily: return .day
        case .weekly: return .weekOfYear
        case .monthly: return .month
        }
    }
}

struct CompletedReportPeriod {
    let kind: ReportKind
    let interval: DateInterval
    let dueAt: Date
    let identifier: String

    static func latest(for kind: ReportKind, now: Date, calendar inputCalendar: Calendar) -> Self? {
        var calendar = inputCalendar
        calendar.firstWeekday = 2
        guard let current = calendar.dateInterval(of: kind.calendarComponent, for: now),
              let previousDate = calendar.date(byAdding: kind.calendarComponent, value: -1, to: current.start),
              let previous = calendar.dateInterval(of: kind.calendarComponent, for: previousDate),
              let dueAt = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: current.start) else {
            return nil
        }
        let parts = calendar.dateComponents([.year, .month, .day], from: previous.start)
        let identifier = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        return Self(kind: kind, interval: previous, dueAt: dueAt, identifier: identifier)
    }

    func message(usage: UsageStore, calendar: Calendar, applications: AppUsageStore? = nil) -> String? {
        UsageReportFormatter.message(kind: kind, interval: interval, usage: usage, calendar: calendar, applications: applications)
    }
}

enum UsageReportFormatter {
    static func current(kind: ReportKind, now: Date, usage: UsageStore, calendar inputCalendar: Calendar, applications: AppUsageStore? = nil) -> String? {
        var calendar = inputCalendar
        calendar.firstWeekday = 2
        guard let interval = calendar.dateInterval(of: kind.calendarComponent, for: now) else { return nil }
        return message(kind: kind, interval: interval, usage: usage, calendar: calendar, asOf: now, applications: applications)
    }

    static func message(kind: ReportKind, interval: DateInterval, usage: UsageStore,
                        calendar: Calendar, asOf: Date? = nil, activity: ActivityLogStore = .shared, applications: AppUsageStore? = nil) -> String? {
        var activeSeconds = 0.0
        var screenOnSeconds = 0.0
        var observedSeconds = 0.0
        var incompleteMetrics = false
        var displaySleepCount = 0
        var lockCount = 0
        var recordedDays = 0
        var date = interval.start
        while date < min(interval.end, asOf ?? interval.end) {
            if usage.hasRecord(on: date) {
                let day = usage.day(on: date)
                activeSeconds += day.activeSeconds
                screenOnSeconds += day.screenOnSeconds
                observedSeconds += day.observedSeconds
                incompleteMetrics = incompleteMetrics || day.legacyMetricsIncomplete
                displaySleepCount += day.displaySleepCount
                lockCount += day.lockCount
                recordedDays += 1
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: date) else { break }
            date = next
        }
        guard recordedDays > 0 else { return nil }

        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let lastDay = calendar.date(byAdding: .day, value: -1, to: interval.end) ?? interval.start
        let dateLabel = kind == .daily
            ? formatter.string(from: interval.start)
            : "\(formatter.string(from: interval.start)) 至 \(formatter.string(from: lastDay))"
        let currentSuffix = asOf == nil ? "" : "（截至目前）"
        let recordedDaysLine = kind == .daily ? "" : "\n记录天数：\(recordedDays) 天"
        let noNewCoverage = incompleteMetrics && observedSeconds == 0
        let screenOnLine = noNewCoverage ? "历史未记录" : UsageStore.formatDuration(screenOnSeconds)
        let observedLine = noNewCoverage ? "历史未记录" : UsageStore.formatDuration(observedSeconds)
        let historyNote = incompleteMetrics ? "\n历史亮屏和监测数据不完整。" : ""
        let security = activity.securitySummary(
            in: DateInterval(start: interval.start, end: min(interval.end, asOf ?? interval.end)), limit: 3)
        let applicationSummary: String
        if let applications, applications.enabled || !applications.rankings(in: interval).isEmpty {
            applicationSummary = "\n\n" + applications.report(in: interval)
        } else { applicationSummary = "" }
        return "\(kind.title) · \(dateLabel)\(currentSuffix)\n互动时间：\(UsageStore.formatDuration(activeSeconds))\n亮屏时间：\(screenOnLine)\n监测时长：\(observedLine)\n熄屏操作：\(displaySleepCount) 次；锁屏操作：\(lockCount) 次\(recordedDaysLine)\n互动按键鼠空闲阈值估算；仅统计 ScreenGuard 运行期间。\(historyNote)\n\n\(security)\(applicationSummary)"
    }
}

@MainActor
final class ReportScheduler {
    static let shared = ReportScheduler()

    private let defaults = UserDefaults.standard
    private let usage = UsageStore.shared
    private let applications = AppUsageStore.shared
    private var inFlight = Set<ReportKind>()
    private var retryAfter = [ReportKind: Date]()

    func check(now: Date = Date(), onFailure: @escaping (String) -> Void = { _ in }) {
        guard OutboundNotification.available else { return }
        let calendar = Calendar.current
        for kind in ReportKind.allCases where defaults.bool(forKey: kind.settingKey) {
            guard let period = CompletedReportPeriod.latest(for: kind, now: now, calendar: calendar),
                  now >= period.dueAt,
                  defaults.string(forKey: kind.sentKey) != period.identifier,
                  !inFlight.contains(kind),
                  now >= (retryAfter[kind] ?? .distantPast),
                  let message = period.message(usage: usage, calendar: calendar, applications: applications) else { continue }

            inFlight.insert(kind)
            OutboundNotification.send(.report("\n\(message)")) { [weak self] error in
                guard let self else { return }
                self.inFlight.remove(kind)
                if let error {
                    self.retryAfter[kind] = Date().addingTimeInterval(30 * 60)
                    onFailure("\(kind.title)发送失败：\(error)")
                } else {
                    self.defaults.set(period.identifier, forKey: kind.sentKey)
                    self.retryAfter[kind] = nil
                }
            }
        }
    }
}
