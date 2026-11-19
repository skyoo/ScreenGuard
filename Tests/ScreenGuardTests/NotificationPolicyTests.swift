import Foundation
import Testing
@testable import ScreenGuard

struct NotificationPolicyTests {
    @Test func crossingMidnightNightRulesAndAwayPriorityUseOccurrenceTime() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        func date(_ hour: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: hour))! }
        var policy = NotificationPreferences()
        #expect(policy.scene(at: date(23), away: false, calendar: calendar) == .daily)
        #expect(policy.allows(.screen, in: .daily))
        policy.nightEnabled = true
        #expect(policy.scene(at: date(23), away: false, calendar: calendar) == .night)
        #expect(policy.scene(at: date(7), away: false, calendar: calendar) == .night)
        #expect(policy.scene(at: date(8), away: false, calendar: calendar) == .daily)
        #expect(policy.scene(at: date(23), away: true, calendar: calendar) == .away)
        #expect(!policy.allows(.screen, in: .night) && policy.allows(.authenticationFailure, in: .night))
        policy.nightEnd = policy.nightStart
        #expect(policy.scene(at: date(23), away: false, calendar: calendar) == .daily)
    }

    @MainActor @Test func disablingCategoryDropsPendingQueueAndKeepsLocalEvidence() throws {
        let suite = "ScreenGuardPolicy.\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let log = ActivityLogStore(fileURL: nil)
        var count = 0
        let monitor = SystemSecurityMonitor(defaults: defaults, activity: log, notificationAvailable: { true }, sendNotification: { _, completion in count += 1; completion(nil) })
        monitor.apply(SecurityScan(date: Date(), protections: ["firewall": .enabled], sessions: [], listeners: []))
        monitor.apply(SecurityScan(date: Date(), protections: ["firewall": .disabled], sessions: [], listeners: []))
        #expect(monitor.pendingCount == 1)
        monitor.notificationPolicy.update { $0.set(.configuration, in: .daily, enabled: false) }
        monitor.flushAlerts()
        #expect(count == 0 && monitor.pendingCount == 0)
        #expect(log.events.contains { $0.kind == .protectionChanged })
        let restored = NotificationPolicyStore(defaults: defaults)
        #expect(!restored.preferences.allows(.configuration, in: .daily))
        monitor.notificationPolicy.update { $0.set(.configuration, in: .daily, enabled: true) }
        monitor.flushAlerts()
        #expect(count == 0)
    }

    @MainActor @Test func awayScreenNotificationsShareOnePathAndRespectCategoryAndMasterSwitches() throws {
        let suite = "ScreenGuardAwayPolicy.\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "screenGuard.notification.stateChanges")
        let monitor = SystemSecurityMonitor(defaults: defaults, activity: ActivityLogStore(fileURL: nil), notificationAvailable: { false })
        monitor.arm(lock: .locked)
        monitor.observe(.init(display: .asleep, lock: .locked))
        monitor.observe(.init(display: .awake, lock: .unlocked))
        #expect(monitor.pendingCount == 0) // no duplicate generic awayActivity alert
        #expect(monitor.allowsStateNotification(.unlock, at: Date()))
        monitor.notificationPolicy.update { $0.set(.unlock, in: .away, enabled: false) }
        #expect(!monitor.allowsStateNotification(.unlock, at: Date()))
        monitor.alertsEnabled = false
        #expect(!monitor.allowsStateNotification(.screen, at: Date()))
    }

    @MainActor @Test func failedBatchKeepsItsPayloadWhenNewHigherPriorityEventsArrive() throws {
        let suite = "ScreenGuardBatch.\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let log = ActivityLogStore(fileURL: nil)
        var payloads: [String] = []
        let monitor = SystemSecurityMonitor(defaults: defaults, activity: log, notificationAvailable: { true }, sendNotification: { text, completion in
            payloads.append(text); completion("模拟失败")
        })
        let listener = TCPListener(address: "*", port: 2222)
        monitor.apply(SecurityScan(date: Date(), protections: ["firewall": .enabled], sessions: [], listeners: []))
        monitor.apply(SecurityScan(date: Date(), protections: nil, sessions: [], listeners: [listener]))
        monitor.flushAlerts()
        #expect(payloads.count == 1)
        monitor.apply(SecurityScan(date: Date(), protections: ["firewall": .disabled], sessions: [], listeners: [listener]))
        #expect(monitor.pendingCount == 2)
        monitor.flushAlerts(now: Date().addingTimeInterval(301))
        #expect(payloads.count == 2 && payloads[0] == payloads[1])
    }
}
