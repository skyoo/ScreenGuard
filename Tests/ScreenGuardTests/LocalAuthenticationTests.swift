import Foundation
import Testing
@testable import ScreenGuard

struct LocalAuthenticationTests {
    private let now = Date(timeIntervalSince1970: 1_794_469_200)

    private func output(_ messages: [String], path: String = "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow",
                        subsystem: String = "com.apple.loginwindow.logging", finished: Bool = true) throws -> SecurityCommandResult {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
        var rows = try messages.enumerated().map { index, text in
            let row: [String: Any] = ["eventType": "logEvent", "processImagePath": path, "subsystem": subsystem,
                "eventMessage": text, "timestamp": formatter.string(from: now.addingTimeInterval(-10)),
                "bootUUID": "test", "machTimestamp": index, "processID": 55]
            return String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self)
        }
        if finished { rows.append(#"{"finished":1}"#) }
        return .init(output: rows.joined(separator: "\n"), exitCode: 0)
    }

    @Test func explicitFailuresExcludeCancellationAndSystemErrors() throws {
        let result = try output([
            "-[LWScreenLockAuthentication _authCopyRightsWithUsername:password:continuityHints:localAuthenticationHints:] | Screensaver authorization failed: -60005, looking for auth error",
            "auth | ======== APEventTouchIDNoMatch =========",
            "auth |      password incorrect AND either _userSwitchedOut or user clicked FUS button so resetting result to kLWAskForPasswordCorrect",
            "auth |      pam_authenticate failed with error: 9",
            "auth | Ignoring APEventTouchIDFailed for LAErrorAppCancel",
            "auth | ======== APEventTouchIDFailed =========",
            "auth | Screensaver authorization failed: -60006, looking for auth error",
            "auth | Screensaver authorization failed: -60008, looking for auth error",
            "auth |      pam_authenticate failed with error: 4",
            "auth | ERROR | AuthorizationCreate failed with error: -60005",
            "Failed to set up CFPasteboardRef"
        ])
        let read = try #require(LocalAuthenticationReader.parse(result, from: now.addingTimeInterval(-60), now: now))
        #expect(read.events.count == 4)
        #expect(read.events.filter { $0.failure == .passwordRejected }.count == 1)
        #expect(read.events.filter { $0.failure == .authenticationDenied }.count == 2)
        #expect(read.events.filter { $0.failure == .touchIDNoMatch }.count == 1)
        #expect(read.events.allSatisfy { !$0.summary.contains("_authCopyRights") })
    }

    @Test func wrongSourceUnrecognizedMessagesAndIncompleteQueriesDoNotBecomeFailures() throws {
        let message = "auth | ======== APEventTouchIDNoMatch ========="
        let from = now.addingTimeInterval(-60)
        for result in [try output([message], path: "/tmp/loginwindow"), try output([message], subsystem: "untrusted"),
                       try output(["prefix | " + message + " extra injected content"])] {
            #expect(LocalAuthenticationReader.parse(result, from: from, now: now)?.events.isEmpty == true)
        }
        #expect(LocalAuthenticationReader.parse(try output([], finished: false), from: from, now: now) == nil)
        #expect(LocalAuthenticationReader.parse(.init(output: "", exitCode: 1), from: from, now: now) == nil)
        #expect(LocalAuthenticationReader.parse(.init(output: "truncated", exitCode: 0), from: from, now: now) == nil)
        #expect(LocalAuthenticationReader.parse(try output([message]), from: now, now: now)?.events.isEmpty == true)
    }

    @MainActor @Test func recordsAndNotificationsSurviveOverlapRestartAndReadFailure() throws {
        let suite = "LocalAuthenticationTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let log = ActivityLogStore(fileURL: nil)
        let time = Date()
        let event = LocalAuthenticationEvent(id: "same-real-event", date: time, failure: .authenticationDenied)
        let scan = SecurityScan(date: time, protections: nil, sessions: [], listeners: [],
            localAuthentication: .init(readAt: time, events: [event, event]), localAuthenticationQueried: true)
        var sent = ""
        let monitor = SystemSecurityMonitor(defaults: defaults, activity: log, notificationAvailable: { true },
            sendNotification: { text, completion in sent = text; completion(nil) })
        monitor.apply(scan)
        monitor.apply(scan)
        #expect(log.events.filter { $0.kind == .localAuthenticationFailed }.count == 1)
        #expect(monitor.pendingCount == 1)
        monitor.flushAlerts()
        #expect(sent.contains("本机登录/锁屏验证失败"))
        #expect(sent.contains("方式未确认"))
        #expect(sent.contains("发生时间："))
        let restarted = SystemSecurityMonitor(defaults: defaults, activity: log)
        restarted.apply(scan)
        #expect(restarted.localAuthenticationEvents.count == 1)
        #expect(restarted.pendingCount == 0)
        restarted.apply(.init(date: time, protections: nil, sessions: [], listeners: [], localAuthenticationQueried: true))
        #expect(restarted.localAuthenticationStatus.contains("未知"))
        #expect(restarted.localAuthenticationEvents.count == 1)
        #expect(log.events.first?.kind == .securityCoverageGap)
    }
}
