import Combine
import Foundation

struct UsageDay: Codable {
    var hourlyActiveSeconds = [Double](repeating: 0, count: 24)
    var hourlyScreenOnSeconds = [Double](repeating: 0, count: 24)
    var hourlyObservedSeconds = [Double](repeating: 0, count: 24)
    var displaySleepCount = 0
    var lockCount = 0
    var legacyMetricsIncomplete = false

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        hourlyActiveSeconds = Self.normalized(try values.decodeIfPresent([Double].self, forKey: .hourlyActiveSeconds))
        let screenOn = try values.decodeIfPresent([Double].self, forKey: .hourlyScreenOnSeconds)
        hourlyScreenOnSeconds = Self.normalized(screenOn)
        hourlyObservedSeconds = Self.normalized(try values.decodeIfPresent([Double].self, forKey: .hourlyObservedSeconds))
        displaySleepCount = try values.decodeIfPresent(Int.self, forKey: .displaySleepCount) ?? 0
        lockCount = try values.decodeIfPresent(Int.self, forKey: .lockCount) ?? 0
        legacyMetricsIncomplete = try values.decodeIfPresent(Bool.self, forKey: .legacyMetricsIncomplete)
            ?? (screenOn == nil)
    }

    private enum CodingKeys: String, CodingKey {
        case hourlyActiveSeconds, hourlyScreenOnSeconds, hourlyObservedSeconds
        case displaySleepCount, lockCount, legacyMetricsIncomplete
    }

    private static func normalized(_ hours: [Double]?) -> [Double] {
        let prefix = Array((hours ?? []).prefix(24))
        return prefix + [Double](repeating: 0, count: 24 - prefix.count)
    }

    var activeSeconds: Double {
        hourlyActiveSeconds.reduce(0, +)
    }

    var screenOnSeconds: Double {
        hourlyScreenOnSeconds.reduce(0, +)
    }

    var observedSeconds: Double {
        hourlyObservedSeconds.reduce(0, +)
    }
}

final class UsageStore: ObservableObject {
    static let shared = UsageStore()

    @Published private(set) var days: [String: UsageDay]
    @Published private(set) var saveError: String?

    private let fileURL: URL?
    private let calendar: Calendar
    private var previousSample: (date: Date, active: Bool, screenOn: Bool)?
    private var lastSavedAt = Date()
    private var dirty = false

    init(fileURL: URL? = UsageStore.defaultFileURL, calendar: Calendar = .current) {
        self.fileURL = fileURL
        self.calendar = calendar
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode([String: UsageDay].self, from: data) {
            days = stored
        } else {
            days = [:]
        }
    }

    func sample(at date: Date = Date(), active: Bool, screenOn: Bool? = nil) {
        let screenOn = screenOn ?? active
        let key = dayKey(for: date)
        if days[key] == nil {
            days[key] = UsageDay()
            dirty = true
        }
        if let previousSample {
            let elapsed = date.timeIntervalSince(previousSample.date)
            if elapsed > 0, elapsed <= 10 {
                addSampledTime(from: previousSample.date, to: date,
                               active: previousSample.active, screenOn: previousSample.screenOn)
            }
        }
        previousSample = (date, active && screenOn, screenOn)
        if date.timeIntervalSince(lastSavedAt) >= 30 { flush() }
    }

    func recordDisplaySleep(at date: Date = Date()) {
        let key = dayKey(for: date)
        var day = days[key, default: UsageDay()]
        day.displaySleepCount += 1
        days[key] = day
        dirty = true
        flush()
    }

    func recordLock(at date: Date = Date()) {
        let key = dayKey(for: date)
        var day = days[key, default: UsageDay()]
        day.lockCount += 1
        days[key] = day
        dirty = true
        flush()
    }

    func day(on date: Date) -> UsageDay {
        days[dayKey(for: date), default: UsageDay()]
    }

    func hasRecord(on date: Date) -> Bool {
        days[dayKey(for: date)] != nil
    }

    func finish(at date: Date = Date()) {
        sample(at: date, active: false, screenOn: false)
        previousSample = nil
        flush()
    }

    func flush() {
        guard dirty, let fileURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try JSONEncoder().encode(days).write(to: fileURL, options: .atomic)
            _ = chmod(fileURL.path, 0o600)
            dirty = false
            lastSavedAt = Date()
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }

    static func formatDuration(_ seconds: Double) -> String {
        let minutes = max(0, Int(seconds / 60))
        let hours = minutes / 60
        if hours == 0 { return "\(minutes) 分钟" }
        return "\(hours) 小时 \(minutes % 60) 分钟"
    }

    private func addSampledTime(from start: Date, to end: Date, active: Bool, screenOn: Bool) {
        var cursor = start
        while cursor < end {
            guard let hourInterval = calendar.dateInterval(of: .hour, for: cursor) else { break }
            let next = min(end, hourInterval.end)
            guard next > cursor else { break }
            let hour = calendar.component(.hour, from: cursor)
            let key = dayKey(for: cursor)
            var day = days[key, default: UsageDay()]
            let seconds = next.timeIntervalSince(cursor)
            day.hourlyObservedSeconds[hour] += seconds
            if screenOn { day.hourlyScreenOnSeconds[hour] += seconds }
            if active { day.hourlyActiveSeconds[hour] += seconds }
            days[key] = day
            dirty = true
            cursor = next
        }
    }

    private func dayKey(for date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static var defaultFileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ScreenGuard", isDirectory: true)
            .appendingPathComponent("usage.json")
    }
}
