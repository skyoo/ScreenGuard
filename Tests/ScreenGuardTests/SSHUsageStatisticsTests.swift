import Foundation
import Testing
@testable import ScreenGuard

struct SSHUsageStatisticsTests {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Shanghai")!; value.firstWeekday = 2
        return value
    }
    private func date(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }
    private func record(_ id: String, start: Date, last: Date?, state: SSHConnectionRecord.State = .ended,
                        ended: Date? = nil) -> SSHConnectionRecord {
        .init(authentication: .init(id: id, date: start, outcome: .accepted, account: "alice", address: "203.0.113.1",
                                   port: 1234, method: "publickey"), lastConfirmedAt: last,
              endedObservedAt: ended ?? last?.addingTimeInterval(30), state: state)
    }

    @Test func crossMidnightClipsToPeriodAndConcurrentConnectionsAddIndependently() {
        let now = date(13, 3)
        let stats = SSHUsageStatistics(records: [
            record("overnight", start: date(12, 23), last: date(13, 2)),
            record("parallel", start: date(13, 1), last: date(13, 2)),
            record("old", start: date(12, 20), last: date(12, 21))],
            interval: calendar.dateInterval(of: .day, for: now)!, now: now)
        #expect(stats.entries.count == 2)
        #expect(stats.confirmedSeconds == 3 * 3600)
        let buckets = stats.buckets(component: .hour, calendar: calendar)
        #expect(buckets.count == 24)
        #expect(buckets[0].seconds == 3600)
        #expect(buckets[1].seconds == 7200)
        #expect(buckets.reduce(0) { $0 + $1.seconds } == stats.confirmedSeconds)
    }

    @Test func unknownRecordsNeverInventTimeAndEndedTailIsExcluded() {
        let now = date(13, 12)
        let stats = SSHUsageStatistics(records: [
            record("unknown", start: date(13, 1), last: nil, state: .unknown),
            record("gap", start: date(13, 2), last: date(13, 3), ended: date(13, 10)),
            record("future", start: date(13, 8), last: date(13, 13), state: .active),
            record("not-yet", start: date(13, 13), last: nil)],
            interval: calendar.dateInterval(of: .day, for: now)!, now: now)
        #expect(stats.entries.count == 3)
        #expect(stats.confirmedSeconds == 3600)
        #expect(stats.incompleteCount == 3)
    }

    @Test func weeklyAndMonthlyTotalsIncludeConnectionsStartedBeforePeriod() {
        let now = date(13, 12)
        let records = [record("long", start: date(1), last: now, state: .active)]
        let week = SSHUsageStatistics(records: records, interval: calendar.dateInterval(of: .weekOfYear, for: now)!, now: now)
        #expect(week.confirmedSeconds == now.timeIntervalSince(date(9)))
        let month = SSHUsageStatistics(records: records, interval: calendar.dateInterval(of: .month, for: now)!, now: now)
        #expect(month.confirmedSeconds == now.timeIntervalSince(date(1)))
        #expect(month.buckets(component: .day, calendar: calendar).reduce(0) { $0 + $1.seconds } == month.confirmedSeconds)
    }

    @Test func staleUnreadableOrFutureSamplesDoNotClaimCurrentlyOnline() {
        let start = date(13, 1), now = date(13, 2)
        var tracker = SSHConnectionTracker()
        var event = record("live", start: start, last: nil).authentication
        event.processID = 100; event.processPath = "/usr/libexec/sshd-session"; event.bootUUID = "test"
        _ = tracker.apply(events: [event], sample: .init(date: now, bootUUID: "test",
            peers: [SSHPeer(address: "203.0.113.1", port: 1234)],
            processes: [100: .running(path: "/usr/libexec/sshd-session", startedAt: start)]), authenticatedRead: true)
        #expect(tracker.currentConnectionCount(at: now) == 1)
        #expect(tracker.currentConnectionCount(at: now.addingTimeInterval(91)) == nil)
        #expect(tracker.currentConnectionCount(at: now.addingTimeInterval(-1)) == nil)
        tracker.invalidateLiveState()
        #expect(tracker.currentConnectionCount(at: now) == nil)
    }
}
