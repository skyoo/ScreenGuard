import Foundation
import Testing
@testable import ScreenGuard

struct SSHRiskTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func event(_ seconds: Double, _ outcome: SSHAuthenticationOutcome = .failed,
                       address: String = "203.0.113.7", account: String = "alice") -> SSHAuthenticationEvent {
        .init(id: UUID().uuidString, date: start.addingTimeInterval(seconds), outcome: outcome,
              account: account, address: address, port: 2000, method: "password")
    }

    @Test func burstThresholdCooldownAndAccountCorrelationSurviveRestart() throws {
        var analyzer = SSHRiskAnalyzer()
        analyzer.finishRead(at: start)
        for i in 0..<4 { #expect(analyzer.observe(event(Double(i)), trusted: [], historical: false).isEmpty) }
        let burst = analyzer.observe(event(4), trusted: [], historical: false)
        #expect(burst.count == 1)
        #expect(burst.first?.text.contains("[警告]") == true)
        analyzer = try JSONDecoder().decode(SSHRiskAnalyzer.self, from: JSONEncoder().encode(analyzer))
        #expect(analyzer.observe(event(5), trusted: [], historical: false).isEmpty)
        #expect(analyzer.observe(event(6, .accepted, account: "bob"), trusted: [], historical: false).first?.text.contains("[高风险]") != true)
        let accepted = analyzer.observe(event(7, .accepted), trusted: ["203.0.113.7"], historical: false)
        #expect(accepted.first?.text.contains("[高风险]") == true)
        #expect(analyzer.observe(event(8, .accepted), trusted: [], historical: false).isEmpty)
    }

    @Test func baselineHistoryAndTrustedSourcesDoNotBecomeNewSourceAlarms() {
        var analyzer = SSHRiskAnalyzer()
        #expect(analyzer.observe(event(0, .accepted), trusted: [], historical: false).isEmpty)
        analyzer.finishRead(at: start)
        #expect(analyzer.observe(event(1, .accepted), trusted: [], historical: false).isEmpty)
        #expect(analyzer.observe(event(2, .accepted, address: "203.0.113.8"), trusted: [], historical: true).isEmpty)
        #expect(analyzer.observe(event(3, .accepted, address: "203.0.113.9"), trusted: ["203.0.113.9"], historical: false).isEmpty)
        #expect(analyzer.observe(event(4, .accepted, address: "203.0.113.10"), trusted: [], historical: false).first?.text.contains("[关注]") == true)
        #expect(analyzer.observe(event(5, .accepted, address: "<private>"), trusted: [], historical: false).isEmpty)
    }

    @Test func exactIPsAreCanonicalizedWithoutTrustingNetworksOrHostnames() {
        #expect(IPAddress.canonical("2001:0DB8:0:0:0:0:0:1") == "2001:db8::1")
        #expect(IPAddress.canonical("::ffff:192.0.2.1") == "192.0.2.1")
        for value in ["example.com", "192.0.2.0/24", "*", "1.2.3.999", "<private>"] {
            #expect(IPAddress.canonical(value) == nil)
        }
    }

    @Test func expiredFailuresOtherSourcesAndFutureRecordsNeverCreateFalseCorrelations() {
        var analyzer = SSHRiskAnalyzer()
        analyzer.finishRead(at: start)
        for i in 0..<3 { _ = analyzer.observe(event(Double(i)), trusted: [], historical: false) }
        #expect(analyzer.observe(event(603, .accepted), trusted: [], historical: false).first?.text.contains("[高风险]") != true)
        for i in 0..<3 { _ = analyzer.observe(event(700 + Double(i)), trusted: [], historical: false) }
        #expect(analyzer.observe(event(699, .accepted), trusted: [], historical: false).isEmpty)
        #expect(analyzer.observe(event(703, .accepted, address: "203.0.113.8"), trusted: [], historical: false).first?.text.contains("[高风险]") != true)
        #expect(analyzer.observe(event(704, .accepted), trusted: [], historical: false).first?.text.contains("[高风险]") == true)
    }

    @MainActor @Test func monitorPersistsRiskAndTrustedSettingsWithoutDuplicateAlerts() throws {
        let suite = "SSHRiskTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let log = ActivityLogStore(fileURL: nil)
        let monitor = SystemSecurityMonitor(defaults: defaults, activity: log, notificationAvailable: { false })
        #expect(monitor.saveTrustedSSHAddresses("bad.ip") != nil)
        #expect(monitor.trustedSSHAddresses.isEmpty)
        #expect(monitor.saveTrustedSSHAddresses("203.0.113.7, ::ffff:203.0.113.7") == nil)
        #expect(monitor.trustedSSHAddresses == ["203.0.113.7"])
        var events = (0..<5).map { event(Double($0)) }
        events.append(event(6, .accepted))
        let scan = SecurityScan(date: start.addingTimeInterval(10), protections: nil, sessions: [], listeners: [],
            authentication: .init(queriedFrom: start, readAt: start.addingTimeInterval(10), events: events), authenticationQueried: true)
        monitor.apply(scan)
        #expect(log.events.filter { $0.kind == .sshRiskDetected }.count == 2)
        let count = log.events.count
        let restarted = SystemSecurityMonitor(defaults: defaults, activity: log, notificationAvailable: { false })
        restarted.apply(scan)
        #expect(log.events.count == count)
        #expect(restarted.trustedSSHAddresses == ["203.0.113.7"])
    }

    @MainActor @Test func riskNotificationsSurviveRoutineAuthenticationFlood() throws {
        let suite = "SSHRiskTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var text = ""
        let monitor = SystemSecurityMonitor(defaults: defaults, activity: ActivityLogStore(fileURL: nil),
            notificationAvailable: { true }, sendNotification: { message, completion in text = message; completion(nil) })
        let events = (0..<80).map { event(Double($0)) }
        monitor.apply(SecurityScan(date: start.addingTimeInterval(100), protections: nil, sessions: [], listeners: [],
            authentication: .init(queriedFrom: start, readAt: start.addingTimeInterval(100), events: events), authenticationQueried: true))
        #expect(monitor.pendingCount == 50)
        monitor.flushAlerts()
        #expect(text.contains("SSH 登录风险"))
        #expect(text.contains("[警告]"))
    }
}
