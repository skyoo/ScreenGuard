import Foundation

enum TimedPauseRequest {
    case minutes(Int)
    case clock(hour: Int, minute: Int)

    static func parse(_ command: String) -> TimedPauseRequest? {
        let fields = command.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count == 3, fields[0] == "pause" else { return nil }
        if fields[1] == "for", fields[2].allSatisfy({ $0.isASCII && $0.isNumber }),
           let minutes = Int(fields[2]), (1...1440).contains(minutes) { return .minutes(minutes) }
        if fields[1] == "until" {
            let clock = fields[2].split(separator: ":", omittingEmptySubsequences: false)
            guard clock.count == 2, clock.allSatisfy({ $0.count == 2 && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
                  let hour = Int(clock[0]), let minute = Int(clock[1]), (0...23).contains(hour), (0...59).contains(minute) else { return nil }
            return .clock(hour: hour, minute: minute)
        }
        return nil
    }

    func deadline(now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .minutes(let minutes):
            guard (1...1440).contains(minutes) else { return nil }
            return now.addingTimeInterval(Double(minutes) * 60)
        case .clock(let hour, let minute):
            guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
            return calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute, second: 0),
                                     matchingPolicy: .nextTime, repeatedTimePolicy: .first)
        }
    }
}

// Owns the existing monitoring preference as well as its optional deadline. No system
// actions or network calls: transitions are delivered once to the application model.
@MainActor
final class MonitoringPauseController {
    struct Change {
        let enabled: Bool
        let resumeAt: Date?
        let automatic: Bool
        let source: ActivitySource

        var detail: String {
            if automatic { return "定时暂停已到期，自动控制已恢复；重新等待完整空闲阈值" }
            if enabled { return "已恢复自动控制；重新等待完整空闲阈值" }
            return resumeAt.map { "自动控制暂停至 \(NotificationText.timestamp($0))" } ?? "自动控制已无限期暂停"
        }
    }

    private enum Keys {
        static let enabled = "screenGuard.monitoring"
        static let resumeAt = "screenGuard.monitoring.resumeAt"
        static let graceUntil = "screenGuard.monitoring.graceUntil"
    }
    private let defaults: UserDefaults
    private(set) var enabled: Bool
    private(set) var resumeAt: Date?
    private(set) var graceUntil: Date?
    var onChange: ((Change) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        resumeAt = enabled ? nil : defaults.object(forKey: Keys.resumeAt) as? Date
        graceUntil = enabled ? defaults.object(forKey: Keys.graceUntil) as? Date : nil
        if enabled { defaults.removeObject(forKey: Keys.resumeAt) }
    }

    @discardableResult
    func pause(until deadline: Date, now: Date = Date(), source: ActivitySource = .menu) -> Bool {
        // A local clock request can span 25 hours when daylight saving time ends.
        guard deadline > now, deadline.timeIntervalSince(now) <= 26 * 3600 else { return false }
        guard enabled || resumeAt != deadline else { return true }
        enabled = false; resumeAt = deadline; graceUntil = nil
        persist()
        onChange?(Change(enabled: false, resumeAt: deadline, automatic: false, source: source))
        return true
    }

    func setEnabled(_ value: Bool, idleMinutes: Int, now: Date = Date(), source: ActivitySource = .menu) {
        guard enabled != value || resumeAt != nil else { return }
        enabled = value; resumeAt = nil
        graceUntil = value ? now.addingTimeInterval(Double(min(120, max(1, idleMinutes))) * 60) : nil
        persist()
        onChange?(Change(enabled: value, resumeAt: nil, automatic: false, source: source))
    }

    @discardableResult
    func checkExpiry(idleMinutes: Int, now: Date = Date()) -> Bool {
        guard !enabled, let resumeAt, now >= resumeAt else { return false }
        enabled = true; self.resumeAt = nil
        graceUntil = now.addingTimeInterval(Double(min(120, max(1, idleMinutes))) * 60)
        persist()
        onChange?(Change(enabled: true, resumeAt: nil, automatic: true, source: .automatic))
        return true
    }

    func mayRunIdleAction(at now: Date = Date()) -> Bool {
        enabled && graceUntil.map { now >= $0 } != false
    }

    private func persist() {
        defaults.set(enabled, forKey: Keys.enabled)
        if let resumeAt { defaults.set(resumeAt, forKey: Keys.resumeAt) }
        else { defaults.removeObject(forKey: Keys.resumeAt) }
        if let graceUntil { defaults.set(graceUntil, forKey: Keys.graceUntil) }
        else { defaults.removeObject(forKey: Keys.graceUntil) }
    }
}
