import Foundation
import Testing
@testable import ScreenGuard

struct SSHAuthenticationTests {
    private let now = Date(timeIntervalSince1970: 1_793_985_900) // 2026-11-07 01:25:00 +0800

    private func output(_ messages: [String], path: String = "/usr/libexec/sshd-session", finished: Bool = true) throws -> SecurityCommandResult {
        var rows: [String] = try messages.enumerated().map { index, message in
            let row: [String: Any] = ["eventType": "logEvent", "processImagePath": path,
                "eventMessage": message, "timestamp": "2026-11-07 01:23:00.197707+0800",
                "bootUUID": "test-boot", "machTimestamp": 1000 + index, "processID": 123]
            return String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self)
        }
        if finished { rows.append(#"{"count":1,"finished":1}"#) }
        return SecurityCommandResult(output: rows.joined(separator: "\n"), exitCode: 0)
    }

    @Test func recognizesExplicitSSHOutcomesAndIgnoresUnrelatedErrors() throws {
        let raw = try output([
            "Failed password for root from 203.0.113.1 port 35328 ssh2",
            "Failed publickey for invalid user test from 2001:db8::1 port 22 ssh2: RSA key",
            "Invalid user guest from 203.0.113.2 port 1234",
            "error: maximum authentication attempts exceeded for invalid user guest from 203.0.113.2 port 1234 ssh2 [preauth]",
            "Accepted publickey for alice from 10.0.0.1 port 22000 ssh2: ED25519 key",
            "send failed: Invalid argument",
            "in pam_sm_authenticate(): Failed to determine Kerberos principal name.",
            "Connection closed by authenticating user root 203.0.113.1 port 35328 [preauth]"
        ])
        let read = try #require(SSHAuthenticationReader.parse(raw, from: now.addingTimeInterval(-300), now: now))
        #expect(read.events.count == 5)
        #expect(read.events.filter { $0.outcome == .failed }.count == 2)
        #expect(read.events.contains { $0.outcome == .invalidUser })
        #expect(read.events.contains { $0.outcome == .attemptsExceeded })
        let accepted = try #require(read.events.first { $0.outcome == .accepted })
        #expect(accepted.method == "publickey")
        #expect(accepted.account == "alice")
        #expect(accepted.address == "10.0.0.1")
        #expect(Set(read.events.map(\.id)).count == 5)
    }

    @Test func incompleteOrFailedLogQueryNeverMeansZeroAttempts() throws {
        let from = now.addingTimeInterval(-300)
        #expect(SSHAuthenticationReader.parse(try output([], finished: false), from: from, now: now) == nil)
        #expect(SSHAuthenticationReader.parse(.init(output: "log: Operation not permitted", exitCode: 1), from: from, now: now) == nil)
        #expect(SSHAuthenticationReader.parse(.init(output: "partial JSON", exitCode: 0), from: from, now: now) == nil)
        let empty = try #require(SSHAuthenticationReader.parse(try output([]), from: from, now: now))
        #expect(empty.events.isEmpty)
    }

    @Test func trustedProcessTimestampAndPrivacyArePreserved() throws {
        let message = "Failed password for <private> from <private> port 35328 ssh2"
        let raw = try output([message])
        let parsed = try #require(SSHAuthenticationReader.parse(raw, from: now.addingTimeInterval(-300), now: now))
        let event = try #require(parsed.events.first)
        #expect(event.summary.contains("来源被系统隐藏"))
        #expect(event.summary.contains("账号被系统隐藏"))
        let repeated = try #require(SSHAuthenticationReader.parse(raw, from: now.addingTimeInterval(-300), now: now))
        #expect(event.id == repeated.events.first?.id)
        let otherProcess = try output([message], path: "/tmp/sshd-session")
        #expect(SSHAuthenticationReader.parse(otherProcess, from: now.addingTimeInterval(-300), now: now)?.events.isEmpty == true)
        #expect(SSHAuthenticationReader.parse(raw, from: now.addingTimeInterval(-60), now: now)?.events.isEmpty == true)
    }

    @MainActor @Test func importedEventsKeepChronologyAndNeverRepeatAfterRestart() throws {
        let suite = "SSHAuthenticationTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "screenGuard.security.alerts")
        let log = ActivityLogStore(fileURL: nil)
        let time = Date()
        log.record(.appStarted, source: .app, at: time)
        let read = SSHAuthenticationRead(queriedFrom: time.addingTimeInterval(-300), readAt: time,
            events: [
                SSHAuthenticationEvent(id: "failed-a", date: time.addingTimeInterval(-120), outcome: .failed,
                    account: "root", address: "203.0.113.1", port: 35328, method: "password"),
                SSHAuthenticationEvent(id: "failed-b", date: time.addingTimeInterval(-119), outcome: .failed,
                    account: "root", address: "203.0.113.1", port: 35328, method: "password")
            ])
        let scan = SecurityScan(date: time, protections: nil, sessions: [], listeners: [],
                                authentication: read, authenticationQueried: true)
        let monitor = SystemSecurityMonitor(defaults: defaults, activity: log)
        monitor.apply(scan)
        #expect(log.events.first?.kind == .appStarted)
        #expect(log.events.filter { $0.kind == .sshAuthenticationFailed }.count == 2)
        #expect(log.events[1].date > log.events[2].date)
        monitor.apply(scan)
        #expect(log.events.count == 3)
        let restarted = SystemSecurityMonitor(defaults: defaults, activity: log)
        restarted.apply(scan)
        #expect(log.events.count == 3)
        #expect(restarted.authenticationEvents.count == 2)
        restarted.apply(SecurityScan(date: time, protections: nil, sessions: [], listeners: [],
                                      authentication: nil, authenticationQueried: true))
        #expect(restarted.authenticationStatus.contains("未知"))
        #expect(restarted.authenticationEvents.count == 2)
        #expect(log.events.first?.kind == .securityCoverageGap)
    }

    @MainActor @Test func historicalFailuresNotifyWhileHistoricalSuccessOnlyImports() throws {
        let suite = "SSHAuthenticationTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let log = ActivityLogStore(fileURL: nil)
        let time = Date()
        let events = [
            SSHAuthenticationEvent(id: "history-failure", date: time.addingTimeInterval(-120), outcome: .failed,
                account: "root", address: "203.0.113.1", port: 35328, method: "password"),
            SSHAuthenticationEvent(id: "history-success", date: time.addingTimeInterval(-119), outcome: .accepted,
                account: "alice", address: "10.0.0.1", port: 35328, method: "publickey")
        ]
        var sent = ""
        let monitor = SystemSecurityMonitor(defaults: defaults, activity: log,
            notificationAvailable: { true }, sendNotification: { text, completion in sent = text; completion(nil) })
        monitor.apply(SecurityScan(date: time, protections: nil, sessions: [], listeners: [],
            authentication: SSHAuthenticationRead(queriedFrom: time.addingTimeInterval(-300), readAt: time, events: events),
            authenticationQueried: true))
        #expect(monitor.pendingCount == 1)
        monitor.flushAlerts()
        #expect(sent.contains("认证失败"))
        #expect(sent.contains("历史补录"))
        #expect(!sent.contains("认证成功"))
        #expect(log.events.filter { $0.kind == .sshAuthenticationAccepted }.count == 1)
    }
}
