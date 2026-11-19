import Foundation
import Testing
@testable import ScreenGuard

struct ReportSchedulerTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.firstWeekday = 1
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    @Test func completedPeriodsUsePreviousFullCalendarPeriod() throws {
        let now = date(2026, 9, 23, 10)
        let daily = try #require(CompletedReportPeriod.latest(for: .daily, now: now, calendar: calendar))
        #expect(daily.interval.start == date(2026, 9, 22))
        #expect(daily.interval.end == date(2026, 9, 23))
        #expect(daily.dueAt == date(2026, 9, 23, 9))
        #expect(daily.identifier == "2026-09-22")

        let weekly = try #require(CompletedReportPeriod.latest(for: .weekly, now: now, calendar: calendar))
        #expect(weekly.interval.start == date(2026, 9, 14))
        #expect(weekly.interval.end == date(2026, 9, 21))
        #expect(weekly.dueAt == date(2026, 9, 21, 9))

        let monthly = try #require(CompletedReportPeriod.latest(for: .monthly, now: now, calendar: calendar))
        #expect(monthly.interval.start == date(2026, 8, 1))
        #expect(monthly.interval.end == date(2026, 9, 1))
        #expect(monthly.dueAt == date(2026, 9, 1, 9))
    }

    @Test func reportSummarizesRecordedUsage() throws {
        let usage = UsageStore(fileURL: nil, calendar: calendar)
        let start = date(2026, 9, 22, 8)
        usage.sample(at: start, active: true)
        usage.sample(at: start.addingTimeInterval(5), active: false)
        usage.recordDisplaySleep(at: start)
        usage.recordLock(at: start)

        let period = try #require(CompletedReportPeriod.latest(
            for: .daily, now: date(2026, 9, 23, 10), calendar: calendar
        ))
        let message = try #require(period.message(usage: usage, calendar: calendar))
        #expect(message.contains("2026-09-22"))
        #expect(message.contains("熄屏操作：1 次；锁屏操作：1 次"))
        #expect(!message.contains("记录天数"))
    }

    @Test func unrecordedPeriodHasNoReport() throws {
        let usage = UsageStore(fileURL: nil, calendar: calendar)
        let period = try #require(CompletedReportPeriod.latest(
            for: .daily, now: date(2026, 9, 23, 10), calendar: calendar
        ))
        #expect(period.message(usage: usage, calendar: calendar) == nil)
    }

    @Test func activeTimeIsSplitAcrossMidnight() {
        let usage = UsageStore(fileURL: nil, calendar: calendar)
        let beforeMidnight = date(2026, 9, 22).addingTimeInterval(24 * 3600 - 3)
        usage.sample(at: beforeMidnight, active: true)
        usage.sample(at: beforeMidnight.addingTimeInterval(6), active: false)
        #expect(usage.day(on: beforeMidnight).activeSeconds == 3)
        #expect(usage.day(on: beforeMidnight.addingTimeInterval(6)).activeSeconds == 3)
        #expect(usage.day(on: beforeMidnight).observedSeconds == 3)
        #expect(usage.day(on: beforeMidnight.addingTimeInterval(6)).observedSeconds == 3)
    }

    @Test func screenOnAndCoverageAreIndependentOfInteraction() {
        let usage = UsageStore(fileURL: nil, calendar: calendar)
        let start = date(2026, 9, 22, 8)
        usage.sample(at: start, active: true, screenOn: true)
        usage.sample(at: start.addingTimeInterval(5), active: false, screenOn: true)
        usage.sample(at: start.addingTimeInterval(10), active: false, screenOn: false)
        usage.sample(at: start.addingTimeInterval(15), active: false, screenOn: false)
        usage.sample(at: start.addingTimeInterval(60), active: true, screenOn: true)

        let day = usage.day(on: start)
        #expect(day.activeSeconds == 5)
        #expect(day.screenOnSeconds == 10)
        #expect(day.observedSeconds == 15)
    }

    @Test func oldUsageFileKeepsInteractionAndMarksMissingMetrics() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let old = #"{"2026-09-22":{"hourlyActiveSeconds":[120],"displaySleepCount":2,"lockCount":1}}"#
        try Data(old.utf8).write(to: url)

        let usage = UsageStore(fileURL: url, calendar: calendar)
        let day = usage.day(on: date(2026, 9, 22))
        #expect(day.activeSeconds == 120)
        #expect(day.hourlyActiveSeconds.count == 24)
        #expect(day.screenOnSeconds == 0)
        #expect(day.legacyMetricsIncomplete)
        let report = try #require(UsageReportFormatter.current(
            kind: .daily, now: date(2026, 9, 22, 10), usage: usage, calendar: calendar
        ))
        #expect(report.contains("亮屏时间：历史未记录"))
        #expect(report.contains("监测时长：历史未记录"))

        usage.sample(at: date(2026, 9, 22, 11), active: false, screenOn: true)
        usage.sample(at: date(2026, 9, 22, 11).addingTimeInterval(5), active: false, screenOn: true)
        usage.flush()
        let reloaded = UsageStore(fileURL: url, calendar: calendar).day(on: date(2026, 9, 22))
        #expect(reloaded.activeSeconds == 120)
        #expect(reloaded.screenOnSeconds == 5)
        #expect(reloaded.legacyMetricsIncomplete)
    }

    @Test func commandReportUsesCurrentPeriod() throws {
        let usage = UsageStore(fileURL: nil, calendar: calendar)
        usage.recordLock(at: date(2026, 9, 23, 8))
        let now = date(2026, 9, 23, 10)
        let daily = try #require(UsageReportFormatter.current(
            kind: .daily, now: now, usage: usage, calendar: calendar
        ))
        #expect(daily.contains("日报 · 2026-09-23（截至目前）"))
        #expect(daily.contains("锁屏操作：1 次"))
        #expect(!daily.contains("记录天数"))

        let weekly = try #require(UsageReportFormatter.current(
            kind: .weekly, now: now, usage: usage, calendar: calendar
        ))
        #expect(weekly.contains("2026-09-21 至 2026-09-27"))
        #expect(weekly.contains("记录天数：1 天"))
    }
}
