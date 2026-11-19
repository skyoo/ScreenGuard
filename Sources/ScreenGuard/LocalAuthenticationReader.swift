import CryptoKit
import Foundation

enum LocalAuthenticationFailure: String, Codable {
    case passwordRejected, touchIDNoMatch, authenticationDenied

    var title: String {
        switch self {
        case .passwordRejected: return "登录窗口报告密码错误"
        case .touchIDNoMatch: return "登录窗口指纹不匹配"
        case .authenticationDenied: return "登录窗口认证被拒绝（方式未确认）"
        }
    }
}

struct LocalAuthenticationEvent: Codable, Identifiable {
    let id: String
    let date: Date
    let failure: LocalAuthenticationFailure

    var summary: String { failure.title + "；来源：本机登录/锁屏界面；账号未由该日志确认" }
}

struct LocalAuthenticationRead {
    let readAt: Date
    let events: [LocalAuthenticationEvent]
}

// A best-effort adapter for loginwindow's visible logs, not a global authentication API.
// Only allow known messages from Apple's actual loginwindow process and subsystem.
enum LocalAuthenticationReader {
    static let predicate = #"process == "loginwindow" AND subsystem == "com.apple.loginwindow.logging" AND (eventMessage CONTAINS "password incorrect" OR eventMessage CONTAINS "APEventTouchIDNoMatch" OR eventMessage CONTAINS "Screensaver authorization failed" OR eventMessage CONTAINS "pam_authenticate failed")"#

    static func read(since: Date, now: Date = Date()) -> LocalAuthenticationRead? {
        // Avoid scanning a full day's noisy authentication logs every time the app starts.
        let seconds = max(60, min(3_600, Int(ceil(now.timeIntervalSince(since)))))
        let result = SecurityCommandRunner.run("/usr/bin/log", [
            "show", "--last", String(seconds), "--style", "ndjson", "--info", "--predicate", predicate
        ], timeout: 8)
        return parse(result, from: now.addingTimeInterval(-Double(seconds)), now: now)
    }

    static func parse(_ result: SecurityCommandResult, from: Date, now: Date) -> LocalAuthenticationRead? {
        guard result.succeeded else { return nil }
        var events: [LocalAuthenticationEvent] = []
        var finished = false
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
        for line in result.output.split(separator: "\n") {
            guard let data = String(line).data(using: .utf8),
                  let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            if let footer = row["finished"] as? NSNumber, footer.intValue == 1 { finished = true; continue }
            guard row["eventType"] as? String == "logEvent",
                  row["processImagePath"] as? String == "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow",
                  row["subsystem"] as? String == "com.apple.loginwindow.logging",
                  let text = row["eventMessage"] as? String,
                  let timestamp = row["timestamp"] as? String, let date = formatter.date(from: timestamp),
                  date >= from, date <= now, let failure = classify(text) else { continue }
            let identity = "\(row["bootUUID"] ?? "")|\(row["machTimestamp"] ?? timestamp)|\(row["processID"] ?? "")|\(text)"
            let id = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
            // Persist only a fixed, sanitized classification. Never retain the raw authentication message.
            events.append(LocalAuthenticationEvent(id: id, date: date, failure: failure))
        }
        guard finished else { return nil }
        return LocalAuthenticationRead(readAt: now, events: events.sorted { $0.date < $1.date })
    }

    private static func classify(_ text: String) -> LocalAuthenticationFailure? {
        if text.range(of: #"\|\s+password incorrect AND either _userSwitchedOut or user clicked FUS button so resetting result to kLWAskForPasswordCorrect\s*$"#,
                      options: .regularExpression) != nil { return .passwordRejected }
        if text.range(of: #"\|\s*=+ APEventTouchIDNoMatch =+\s*$"#, options: .regularExpression) != nil { return .touchIDNoMatch }
        // -60005 is errAuthorizationDenied; cancellation (-60006) and internal errors are excluded.
        if text.range(of: #"\|\s*Screensaver authorization failed: -60005, looking for auth error\s*$"#,
                      options: .regularExpression) != nil { return .authenticationDenied }
        // Darwin PAM_AUTH_ERR (9), PAM_MAXTRIES (8), PAM_USER_UNKNOWN (13).
        // System failures, unavailable services and cancellation do not establish rejected credentials.
        if text.range(of: #"\|\s+pam_authenticate failed with error: (8|9|13)\s*$"#,
                      options: .regularExpression) != nil { return .authenticationDenied }
        return nil
    }
}
