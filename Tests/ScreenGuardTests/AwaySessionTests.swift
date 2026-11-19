import Foundation
import Testing
@testable import ScreenGuard

struct AwaySessionTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func event(_ kind: ActivityKind, _ date: Date) -> ActivityEvent {
        ActivityEvent(id: UUID(), date: date, kind: kind, source: .system, detail: "测试日志", actor: nil)
    }

    @Test func waitsForConfirmedLockAndCancelledPeriodIsNotReportedAsCovered() {
        var tracker = AwaySessionTracker()
        tracker.request(lock: .unlocked, at: start)
        tracker.sample(.init(display: .awake, lock: .unlocked), active: false, at: start.addingTimeInterval(5))
        tracker.ingest([event(.displayWoke, start.addingTimeInterval(2))])
        #expect(tracker.current?.startedAt == nil)
        #expect(tracker.current?.observations.isEmpty == true)
        let finished = tracker.finish(at: start.addingTimeInterval(10))
        #expect(finished?.report().contains("未正式开始") == true)
    }

    @Test func coverageExcludesGapsUnknownStatesAndRestartWhileLateLogsUpdateClosedPeriod() throws {
        var tracker = AwaySessionTracker()
        tracker.request(lock: .unlocked, at: start)
        tracker.sample(.init(display: .asleep, lock: .locked), active: true, at: start.addingTimeInterval(10))
        tracker.sample(.init(display: .asleep, lock: .locked), active: true, at: start.addingTimeInterval(15))
        #expect(tracker.current?.coverageSeconds == 5)
        let gap = tracker.sample(.init(display: .unknown, lock: .unknown), active: true, at: start.addingTimeInterval(20))
        #expect(gap)
        tracker.sample(.init(display: .awake, lock: .unlocked), active: true, at: start.addingTimeInterval(80))
        #expect(tracker.current?.coverageSeconds == 5)
        let wake = event(.displayWoke, start.addingTimeInterval(75))
        tracker.ingest([wake, wake])
        #expect(tracker.current?.observations.count == 1)
        var restored = try JSONDecoder().decode(AwaySessionTracker.self, from: JSONEncoder().encode(tracker))
        restored.restart()
        restored.sample(.init(display: .awake, lock: .unlocked), active: false, at: start.addingTimeInterval(100))
        #expect(restored.current?.coverageSeconds == 5)
        restored.finish(at: start.addingTimeInterval(120))
        restored.ingest([event(.localAuthenticationFailed, start.addingTimeInterval(50)), event(.localAuthenticationFailed, start.addingTimeInterval(130))])
        #expect(restored.lastCompleted?.observations.count == 2)
        #expect(restored.lastCompleted?.report().contains("覆盖存在缺口") == true)
        #expect(restored.current == nil)
    }

    @Test func boundedEventsAndHistoryDoNotDeleteActivePeriod() {
        var tracker = AwaySessionTracker()
        tracker.request(lock: .locked, at: start)
        tracker.ingest((1...205).map { event(.sshAuthenticationFailed, start.addingTimeInterval(Double($0))) })
        tracker.ingest([])
        #expect(tracker.current?.observations.count == 200 && tracker.current?.truncated == true)
        tracker.finish(at: start.addingTimeInterval(300))
        for offset in 1...40 {
            let date = start.addingTimeInterval(Double(offset * 600))
            tracker.request(lock: .locked, at: date); tracker.finish(at: date.addingTimeInterval(60))
        }
        tracker.request(lock: .locked, at: start.addingTimeInterval(25_000))
        #expect(tracker.periods.count == 30)
        tracker.prune(now: start.addingTimeInterval(100 * 86_400))
        #expect(tracker.periods.count == 1 && tracker.current != nil)
    }

    @MainActor @Test func disarmRecordsOneSummaryAndQueryDoesNotResendAfterLateImport() throws {
        let suite = "ScreenGuardAway.\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let log = ActivityLogStore(fileURL: nil)
        var messages: [String] = []
        let monitor = SystemSecurityMonitor(defaults: defaults, activity: log, notificationAvailable: { true }, sendNotification: { text, completion in
            messages.append(text); completion(nil)
        })
        monitor.arm(lock: .locked)
        let now = Date()
        log.record(.localAuthenticationFailed, source: .system, at: now)
        monitor.disarm(); monitor.disarm()
        #expect(log.events.filter { $0.kind == .awaySummary }.count == 1)
        monitor.flushAlerts()
        #expect(messages.count == 1 && messages[0].contains("本机认证失败日志 1 条"))
        log.record(.sshAuthenticationFailed, source: .system, at: now)
        #expect(monitor.awayReport(previous: true).contains("SSH 失败日志 1 条"))
        monitor.flushAlerts()
        #expect(messages.count == 1)
    }
}
