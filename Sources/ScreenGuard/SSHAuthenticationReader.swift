import CryptoKit
import Foundation

enum SSHAuthenticationOutcome: String, Codable {
    case failed, invalidUser, accepted, attemptsExceeded

    var title: String {
        switch self {
        case .failed: return "SSH 认证失败"
        case .invalidUser: return "SSH 无效账号请求"
        case .accepted: return "SSH 认证成功"
        case .attemptsExceeded: return "SSH 认证尝试超限"
        }
    }
}

struct SSHAuthenticationEvent: Codable, Identifiable {
    let id: String
    let date: Date
    let outcome: SSHAuthenticationOutcome
    let account: String
    let address: String
    let port: Int?
    let method: String?
    var processID: Int32? = nil
    var bootUUID: String? = nil
    var processPath: String? = nil

    var summary: String {
        let source = address == "<private>" ? "来源被系统隐藏" : "来源 \(address)"
        let user = account == "<private>" ? "账号被系统隐藏" : "账号 \(account)"
        return "\(outcome.title)：\(source)，\(user)" + (method.map { "，方式 \($0)" } ?? "")
    }
}

struct SSHAuthenticationRead {
    let queriedFrom: Date
    let readAt: Date
    let events: [SSHAuthenticationEvent]
}

enum SSHAuthenticationReader {
    // Match actual authentication outcomes. Socket failures and PAM capability negotiation are not password failures.
    static let predicate = #"(process == "sshd" OR process == "sshd-session" OR process == "sshd-auth") AND (eventMessage BEGINSWITH "Failed " OR eventMessage BEGINSWITH "Invalid user " OR eventMessage BEGINSWITH "Accepted " OR eventMessage CONTAINS "maximum authentication attempts exceeded")"#

    static func read(since date: Date, now: Date = Date()) -> SSHAuthenticationRead? {
        let seconds = max(60, min(86_400, Int(ceil(now.timeIntervalSince(date)))))
        let start = now.addingTimeInterval(-Double(seconds))
        let result = SecurityCommandRunner.run("/usr/bin/log", [
            "show", "--last", String(seconds), "--style", "ndjson", "--info", "--predicate", predicate
        ], timeout: 10)
        return parse(result, from: start, now: now)
    }

    static func parse(_ result: SecurityCommandResult, from start: Date, now: Date) -> SSHAuthenticationRead? {
        guard result.succeeded else { return nil }
        var events: [SSHAuthenticationEvent] = []
        var finished = false
        for line in result.output.split(separator: "\n") {
            guard let data = String(line).data(using: .utf8),
                  let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            if let footer = row["finished"] as? NSNumber, footer.intValue == 1 { finished = true; continue }
            guard row["eventType"] as? String == "logEvent" else { continue }
            if let event = parseEvent(row), event.date >= start, event.date <= now { events.append(event) }
        }
        // Empty/partial output cannot attest to a successful query with zero authentication events.
        guard finished else { return nil }
        return SSHAuthenticationRead(queriedFrom: start, readAt: now, events: events.sorted { $0.date < $1.date })
    }

    private static func parseEvent(_ row: [String: Any]) -> SSHAuthenticationEvent? {
        let trustedProcesses: Set<String> = ["/usr/sbin/sshd", "/usr/libexec/sshd-session", "/usr/libexec/sshd-auth"]
        guard let path = row["processImagePath"] as? String, trustedProcesses.contains(path),
              let text = row["eventMessage"] as? String,
              let timestamp = row["timestamp"] as? String, let date = parseDate(timestamp) else { return nil }
        let patterns: [(String, SSHAuthenticationOutcome?)] = [
            (#"^(Failed|Accepted) (\S+) for (?:invalid user )?(\S+) from (\S+) port (\d+)(?:\s|$)"#, nil),
            (#"^Invalid user (\S+) from (\S+) port (\d+)(?:\s|$)"#, .invalidUser),
            (#"^(?:error: )?maximum authentication attempts exceeded for (?:invalid user )?(\S+) from (\S+) port (\d+)(?:\s|$)"#, .attemptsExceeded)
        ]
        for (pattern, fixedOutcome) in patterns {
            guard let expression = try? NSRegularExpression(pattern: pattern),
                  let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { continue }
            let parts = (1..<match.numberOfRanges).compactMap { index -> String? in
                Range(match.range(at: index), in: text).map { String(text[$0]) }
            }
            let outcome: SSHAuthenticationOutcome
            let account: String
            let host: String
            let port: Int?
            let method: String?
            if let fixedOutcome, parts.count == 3 {
                outcome = fixedOutcome; account = parts[0]; host = parts[1]; port = Int(parts[2]); method = nil
            } else if parts.count == 5 {
                outcome = parts[0] == "Accepted" ? .accepted : .failed
                method = parts[1]; account = parts[2]; host = parts[3]; port = Int(parts[4])
            } else { continue }
            guard account.count <= 128, host.count <= 128, let port, (1...65535).contains(port) else { continue }
            let identity = "\(row["bootUUID"] ?? "")|\(row["machTimestamp"] ?? timestamp)|\(row["processID"] ?? "")|\(text)"
            let id = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
            return SSHAuthenticationEvent(id: id, date: date, outcome: outcome, account: account,
                                           address: host, port: port, method: method,
                                           processID: (row["processID"] as? NSNumber)?.int32Value,
                                           bootUUID: (row["bootUUID"] as? String)?.lowercased(), processPath: path)
        }
        return nil
    }

    private static func parseDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
        return formatter.date(from: text)
    }
}
