import Foundation
import Testing
@testable import ScreenGuard

struct SystemSecurityTests {
    @Test func securityChecksRequireRecognizedSuccessfulOutput() {
        let samples: [(ProtectionCheck, String, String)] = [
            (.firewall, "Firewall is enabled. (State = 1)", "Firewall is disabled. (State = 0)"),
            (.fileVault, "FileVault is On.", "FileVault is Off."),
            (.gatekeeper, "assessments enabled", "assessments disabled"),
            (.sip, "System Integrity Protection status: enabled.", "System Integrity Protection status: disabled.")
        ]
        for (check, enabled, disabled) in samples {
            #expect(check.parse(SecurityCommandResult(output: enabled + "\n", exitCode: 0)) == .enabled)
            #expect(check.parse(SecurityCommandResult(output: disabled, exitCode: 0)) == .disabled)
            #expect(check.parse(SecurityCommandResult(output: enabled, exitCode: 1)) == .unknown)
            #expect(check.parse(SecurityCommandResult(output: "Operation not permitted", exitCode: 0)) == .unknown)
            #expect(check.parse(SecurityCommandResult(output: "", exitCode: nil)) == .unknown)
        }
        #expect(ProtectionCheck.sip.parse(SecurityCommandResult(
            output: "System Integrity Protection status: unknown (Custom Configuration).", exitCode: 0)) == .unknown)
    }

    @Test func readOnlyCommandsHaveDeadlinesAndCaptureExitStatus() {
        let success = SecurityCommandRunner.run("/usr/bin/printf", ["assessments enabled"])
        #expect(success.succeeded)
        #expect(success.output == "assessments enabled")
        #expect(!SecurityCommandRunner.run("/nonexistent/screenguard-check", []).succeeded)
        let start = Date()
        let timeout = SecurityCommandRunner.run("/bin/sleep", ["5"], timeout: 0.05)
        #expect(timeout.exitCode == nil)
        #expect(Date().timeIntervalSince(start) < 2)
    }

    @Test func remoteSessionParsingExcludesLocalSessionsAndPreservesIdentity() throws {
        let text = """
        alice console Nov 7 08:00
        alice ttys001 Nov 7 09:00
        alice ttys002 Nov 7 09:01 (10.0.0.5)
        bob ttys003 Nov 7 09:02 (2001:db8::1)
        """
        let sessions = try #require(SecurityObservationParser.remoteSessions(.init(output: text, exitCode: 0)))
        #expect(sessions.count == 2)
        #expect(Set(sessions.map(\.host)) == ["10.0.0.5", "2001:db8::1"])
        #expect(SecurityObservationParser.remoteSessions(.init(output: "", exitCode: 0)) == [])
        #expect(SecurityObservationParser.remoteSessions(.init(output: "not permitted", exitCode: 0)) == nil)
        #expect(SecurityObservationParser.remoteSessions(.init(output: text, exitCode: 1)) == nil)
    }

    @Test func networkParserIgnoresLoopbackAndOutgoingConnections() throws {
        let output = """
        Active Internet connections (including servers)
        Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)
        tcp4 0 0 127.0.0.1.8000 *.* LISTEN
        tcp6 0 0 ::1.8001 *.* LISTEN
        tcp6 0 0 ::ffff:127.0.0.1.8002 *.* LISTEN
        tcp4 0 0 *.22 *.* LISTEN
        tcp6 0 0 *.22 *.* LISTEN
        tcp4 0 0 192.168.1.2.5900 *.* LISTEN
        tcp6 0 0 fe80::1%en0.8080 *.* LISTEN
        tcp4 0 0 192.168.1.2.55555 1.2.3.4.443 ESTABLISHED
        """
        let listeners = try #require(SecurityObservationParser.listeners(.init(output: output, exitCode: 0)))
        #expect(listeners.map(\.port) == [22, 5900, 8080])
        #expect(listeners.first?.address == "*")
        #expect(SecurityObservationParser.listeners(.init(output: "netstat: Operation not permitted", exitCode: 0)) == nil)
        #expect(SecurityObservationParser.listeners(.init(output: output, exitCode: 1)) == nil)
    }

    @Test func guardWaitsForLockAndNeverTreatsStartupAsAnUnlock() {
        var guardState = AwayGuard()
        guardState.arm(lock: .unlocked)
        #expect(!guardState.active)
        #expect(guardState.observe(.init(display: .awake, lock: .unlocked)).isEmpty)
        #expect(guardState.observe(.init(display: .asleep, lock: .locked)).isEmpty)
        #expect(guardState.active)
        #expect(guardState.observe(.init(display: .unknown, lock: .unknown)).isEmpty)
        let events = guardState.observe(.init(display: .awake, lock: .unlocked))
        #expect(events.count == 2)
        #expect(events.contains { $0.contains("会话已解锁") })
        #expect(guardState.active)
        #expect(guardState.observe(.init(display: .awake, lock: .unlocked)).isEmpty)
        guardState.disarm()
        #expect(guardState.requestedAt == nil)
        #expect(!guardState.active)
    }

    @MainActor @Test func monitorEstablishesBaselineAndKeepsItAcrossQueryFailures() throws {
        let suite = "ScreenGuardSecurityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "screenGuard.security.alerts")
        let log = ActivityLogStore(fileURL: nil)
        let monitor = SystemSecurityMonitor(defaults: defaults, activity: log)
        let existing = RemoteTerminalSession(user: "alice", terminal: "ttys002", host: "10.0.0.5", login: "Nov 7 09:01")
        let listener = TCPListener(address: "*", port: 22)
        monitor.apply(SecurityScan(date: Date(), protections: ["firewall": .enabled], sessions: [existing], listeners: [listener]))
        #expect(log.events.isEmpty)
        monitor.apply(SecurityScan(date: Date(), protections: ["firewall": .unknown], sessions: nil, listeners: nil))
        #expect(monitor.remoteSessions == nil)
        #expect(monitor.listeners == nil)
        monitor.apply(SecurityScan(date: Date(), protections: ["firewall": .unknown], sessions: nil, listeners: nil))
        #expect(log.events.filter { $0.kind == .protectionChanged }.count == 1)
        monitor.apply(SecurityScan(date: Date(), protections: ["firewall": .disabled], sessions: [existing], listeners: [listener]))
        #expect(!log.events.contains { $0.kind == .remoteSessionObserved || $0.kind == .networkExposureChanged })
        let newSession = RemoteTerminalSession(user: "alice", terminal: "ttys003", host: "10.0.0.6", login: "Nov 7 09:02")
        monitor.apply(SecurityScan(date: Date(), protections: nil, sessions: [existing, newSession],
                                   listeners: [listener, TCPListener(address: "*", port: 5900)]))
        #expect(log.events.filter { $0.kind == .remoteSessionObserved }.count == 1)
        #expect(log.events.filter { $0.kind == .networkExposureChanged }.count == 1)
        // Confirmed protection state survives a restart; old session records never become new logins.
        let restored = SystemSecurityMonitor(defaults: defaults, activity: log)
        restored.apply(SecurityScan(date: Date(), protections: ["firewall": .enabled], sessions: [existing], listeners: [listener]))
        #expect(log.events.first?.detail == "防火墙：未开启 → 已开启")
        #expect(log.events.filter { $0.kind == .remoteSessionObserved }.count == 1)
        #expect(monitor.pendingCount == 0)
    }

    @Test func periodicReportIncludesOnlySecurityEventsWithinItsPeriod() throws {
        let log = ActivityLogStore(fileURL: nil)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let interval = DateInterval(start: start, duration: 86_400)
        log.record(.awayActivity, source: .system, detail: "属于此周期", at: start.addingTimeInterval(10))
        log.record(.awayActivity, source: .system, detail: "上一周期", at: start.addingTimeInterval(-1))
        log.record(.awayActivity, source: .system, detail: "下一周期", at: interval.end)
        let usage = UsageStore(fileURL: nil)
        usage.recordLock(at: start)
        let message = try #require(UsageReportFormatter.message(kind: .daily, interval: interval,
            usage: usage, calendar: .current, activity: log))
        #expect(message.contains("属于此周期"))
        #expect(!message.contains("上一周期"))
        #expect(!message.contains("下一周期"))
    }

    @MainActor @Test func failedSecurityAlertsSurviveRestartAndRetryBeforeRemoval() throws {
        let suite = "ScreenGuardSecurityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let log = ActivityLogStore(fileURL: nil)
        var deliveries = 0
        let monitor = SystemSecurityMonitor(defaults: defaults, activity: log,
            notificationAvailable: { true }, sendNotification: { _, completion in
                deliveries += 1
                completion("模拟网络故障")
            })
        monitor.apply(SecurityScan(date: Date(), protections: ["firewall": .enabled], sessions: [], listeners: []))
        monitor.apply(SecurityScan(date: Date(), protections: ["firewall": .disabled], sessions: [], listeners: []))
        #expect(monitor.pendingCount == 1)
        monitor.flushAlerts()
        #expect(deliveries == 1)
        #expect(monitor.pendingCount == 1)
        monitor.flushAlerts()
        #expect(deliveries == 1)
        var sentText = ""
        let restored = SystemSecurityMonitor(defaults: defaults, activity: log,
            notificationAvailable: { true }, sendNotification: { text, completion in
                sentText = text
                completion(nil)
            })
        #expect(restored.pendingCount == 1)
        restored.flushAlerts()
        #expect(sentText.contains("防火墙：已开启 → 未开启"))
        #expect(restored.pendingCount == 0)
        let reloaded = SystemSecurityMonitor(defaults: defaults, activity: log)
        #expect(reloaded.pendingCount == 0)
    }
}
