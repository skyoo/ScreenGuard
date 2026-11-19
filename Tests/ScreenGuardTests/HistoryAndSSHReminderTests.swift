import Foundation
import Testing
@testable import ScreenGuard

struct HistoryAndSSHReminderTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func record(_ id: String = "connection-a", state: SSHConnectionRecord.State = .active,
                        last: Date? = nil) -> SSHConnectionRecord {
        SSHConnectionRecord(authentication: .init(id: id, date: start, outcome: .accepted, account: "alice",
            address: "203.0.113.5", port: 1234, method: "publickey"), lastConfirmedAt: last ?? start.addingTimeInterval(8 * 3600), state: state)
    }
    @Test func longReminderRequiresFreshConfirmedStateAndOnlyNotifiesOnceAcrossRestart() throws {
        let now = start.addingTimeInterval(8 * 3600)
        var reminders = SSHLongConnectionReminders()
        #expect(reminders.observe([record()], at: now).isEmpty)
        reminders.enabled = true
        let first = reminders.observe([record()], at: now)
        #expect(first.count == 1)
        var restored = try JSONDecoder().decode(SSHLongConnectionReminders.self, from: JSONEncoder().encode(reminders))
        #expect(restored.observe([record()], at: now).isEmpty)
        #expect(restored.observe([record("unknown", state: .unknown), record("ended", state: .ended),
                                  record("stale", last: now.addingTimeInterval(-91)), record("future", last: now.addingTimeInterval(1))], at: now).isEmpty)
        restored.hours = 9
        #expect(restored.observe([record("short")], at: now).isEmpty)
    }

    @Test func historyFiltersUseExclusiveEndAndIndependentTypeSourceAndSearch() {
        let events = [ActivityEvent(id: UUID(), date: start, kind: .sshConnectionEnded, source: .system, detail: "alice 203.0.113.5", actor: nil),
                      ActivityEvent(id: UUID(), date: start.addingTimeInterval(60), kind: .monitoringPaused, source: .menu, detail: "alice", actor: nil)]
        let filter = HistoryFilter(interval: .init(start: start, duration: 60), category: .security, source: .system, search: "ALICE")
        #expect(events.filter(filter.matches).count == 1)
        #expect(events.filter(HistoryFilter(source: .dingTalk).matches).isEmpty)
        let records = [record(), record("ended", state: .ended)]
        let ssh = SSHConnectionFilter(state: .active, interval: .init(start: start, duration: 60), search: "203.0.113")
        #expect(records.filter(ssh.matches).map(\.id) == ["connection-a"])
    }

    @Test func csvEscapesExternalTextAndNeverInventsUnknownDuration() {
        #expect(HistoryCSV.cell("a,\"b\"\nc") == "\"a,\"\"b\"\"\nc\"")
        for value in ["=HYPERLINK(\"evil\")", "\t+cmd", "\r@sum(1)", " -123"] {
            #expect(HistoryCSV.cell(value).hasPrefix("\"'"))
        }
        var unknown = record(state: .unknown); unknown.lastConfirmedAt = nil
        let csv = HistoryCSV.connections([unknown])
        #expect(csv.hasPrefix("\u{FEFF}"))
        #expect(csv.contains("\"未知\""))
        #expect(csv.contains("\"\",\"\",\"\"\r\n"))
    }

    @Test func dateRangeIncludesWholeLastDayAndHandlesInvalidOrder() throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 13, hour: 15))!
        let range = HistoryDateRange(enabled: true, start: date, end: date)
        let interval = try #require(range.interval(calendar: calendar))
        #expect(interval.duration == 86_400)
        let invalid = HistoryDateRange(enabled: true, start: date.addingTimeInterval(2 * 86_400), end: date)
        #expect(invalid.interval(calendar: calendar)?.duration == 0)
    }

    @MainActor @Test func disabledSecurityNotificationsRecordReminderAndDoNotBackfillAfterRestart() throws {
        let suite = "ScreenGuardLongSSH.\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let event = SSHAuthenticationEvent(id: "long-ssh", date: start, outcome: .accepted, account: "alice", address: "203.0.113.5",
            port: 1234, method: "publickey", processID: 123, bootUUID: "test-boot", processPath: "/usr/libexec/sshd-session")
        let sample = SSHConnectionSample(date: start.addingTimeInterval(3600), bootUUID: "test-boot",
            peers: [SSHPeer(address: "203.0.113.5", port: 1234)], processes: [123: .running(path: "/usr/libexec/sshd-session", startedAt: start.addingTimeInterval(-1))])
        var tracker = SSHConnectionTracker()
        _ = tracker.apply(events: [event], sample: sample, authenticatedRead: true)
        defaults.set(try JSONEncoder().encode(tracker), forKey: "screenGuard.security.sshConnections.v1")
        defaults.set(false, forKey: "screenGuard.security.alerts")
        let log = ActivityLogStore(fileURL: nil)
        let monitor = SystemSecurityMonitor(defaults: defaults, activity: log, notificationAvailable: { false })
        monitor.configureLongSSHReminders(enabled: true, hours: 1)
        monitor.apply(.init(date: sample.date, protections: nil, sessions: [], listeners: [], connectionSample: sample))
        #expect(log.events.filter { $0.kind == .sshLongConnection }.count == 1)
        #expect(monitor.pendingCount == 0)
        defaults.set(true, forKey: "screenGuard.security.alerts")
        let restored = SystemSecurityMonitor(defaults: defaults, activity: log, notificationAvailable: { false })
        restored.apply(.init(date: sample.date, protections: nil, sessions: [], listeners: [], connectionSample: sample))
        #expect(log.events.filter { $0.kind == .sshLongConnection }.count == 1)
        #expect(restored.pendingCount == 0)
    }
}
