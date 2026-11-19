import Foundation
import Testing
@testable import ScreenGuard

struct MonitoringPauseTests {
    @MainActor @Test func deadlineSurvivesRestartResumesOnceAndWaitsFullIdleThreshold() throws {
        let suite = "ScreenGuardPause.\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let controller = MonitoringPauseController(defaults: defaults)
        #expect(controller.pause(until: start.addingTimeInterval(1800), now: start))
        let restored = MonitoringPauseController(defaults: defaults)
        var transitions = 0
        restored.onChange = { change in transitions += 1; #expect(change.automatic); #expect(change.enabled) }
        #expect(!restored.checkExpiry(idleMinutes: 5, now: start.addingTimeInterval(1799)))
        #expect(restored.checkExpiry(idleMinutes: 5, now: start.addingTimeInterval(1900)))
        #expect(!restored.checkExpiry(idleMinutes: 5, now: start.addingTimeInterval(1901)))
        #expect(transitions == 1 && restored.enabled && restored.resumeAt == nil)
        #expect(!restored.mayRunIdleAction(at: start.addingTimeInterval(2199)))
        #expect(restored.mayRunIdleAction(at: start.addingTimeInterval(2200)))
        let again = MonitoringPauseController(defaults: defaults)
        #expect(!again.mayRunIdleAction(at: start.addingTimeInterval(2000)))
    }

    @MainActor @Test func manualOverridesCancelOrReplaceOldDeadlines() throws {
        let suite = "ScreenGuardPause.\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(), controller = MonitoringPauseController(defaults: defaults)
        #expect(!controller.pause(until: now, now: now))
        #expect(!controller.pause(until: now.addingTimeInterval(27 * 3600), now: now))
        #expect(controller.enabled)
        controller.pause(until: now.addingTimeInterval(60), now: now)
        controller.setEnabled(false, idleMinutes: 5, now: now)
        #expect(controller.resumeAt == nil && !controller.enabled)
        #expect(!controller.checkExpiry(idleMinutes: 5, now: now.addingTimeInterval(3600)))
        controller.pause(until: now.addingTimeInterval(120), now: now)
        controller.pause(until: now.addingTimeInterval(180), now: now)
        #expect(controller.resumeAt == now.addingTimeInterval(180))
        controller.setEnabled(true, idleMinutes: 5, now: now)
        #expect(controller.enabled && controller.resumeAt == nil)
    }

    @Test func fixedSyntaxRejectsInvalidTimesAndClockUsesNextLocalOccurrence() throws {
        for command in ["pause for 0", "pause for 1441", "pause for -1", "pause until 24:00", "pause until 12:60", "pause until 1:02", "pause for 30; reboot", "pause for ３０"] {
            #expect(TimedPauseRequest.parse(command) == nil)
        }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 15))!
        let request = try #require(TimedPauseRequest.parse("pause until 14:00"))
        let deadline = try #require(request.deadline(now: now, calendar: calendar))
        #expect(deadline.timeIntervalSince(now) == 23 * 3600)
        #expect(TimedPauseRequest.minutes(1441).deadline(now: now) == nil)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let beforeDST = calendar.date(from: DateComponents(year: 2026, month: 10, day: 31, hour: 12))!
        let dstEnd = TimedPauseRequest.clock(hour: 12, minute: 0).deadline(now: beforeDST, calendar: calendar)!
        #expect(dstEnd.timeIntervalSince(beforeDST) == 25 * 3600)
    }
}
