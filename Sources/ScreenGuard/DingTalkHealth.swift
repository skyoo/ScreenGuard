import Foundation

enum DingTalkConnectionState: Equatable {
    case disabled
    case notConfigured
    case connecting
    case connected
    case reconnecting
    case disconnected

    var title: String {
        switch self {
        case .disabled: return "已停用"
        case .notConfigured: return "未配置"
        case .connecting: return "正在连接"
        case .connected: return "已连接"
        case .reconnecting: return "等待重连"
        case .disconnected: return "已断开"
        }
    }

    var symbol: String {
        switch self {
        case .disabled: return "pause.circle"
        case .notConfigured: return "questionmark.circle"
        case .connecting, .reconnecting: return "arrow.triangle.2.circlepath"
        case .connected: return "checkmark.circle.fill"
        case .disconnected: return "exclamationmark.triangle.fill"
        }
    }
}

enum DingTalkHelperEvent: Equatable {
    case ready
    case received
    case replied
    case replyFailed(String)
    case audit(ActivityKind, String, String?)

    static func parse(_ line: String) -> Self? {
        if line.trimmingCharacters(in: .whitespacesAndNewlines) == "READY" {
            return .ready
        }
        let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts[0] == "EVENT" else { return nil }
        switch parts[1] {
        case "received": return .received
        case "replied": return .replied
        case "reply_failed":
            return .replyFailed(parts.dropFirst(2).joined(separator: "\t"))
        case "command", "result", "denied", "rate_limited", "duplicate":
            guard parts.count == 4 else { return nil }
            let kind: ActivityKind
            switch parts[1] {
            case "command": kind = .remoteCommand
            case "result": kind = .commandResult
            case "rate_limited": kind = .commandRateLimited
            case "duplicate": kind = .duplicateCommand
            default: kind = .securityDenied
            }
            let labels = ["whitelist": "账号不在白名单", "read_only": "只读模式禁止控制操作",
                          "replay_unavailable": "命令去重检查失败，未执行",
                          "expired": "消息过期或早于接收器启动，未执行",
                          "missing_timestamp": "消息缺少发送时间，仅允许查询"]
            let detail = labels[String(parts[2])] ?? String(parts[2])
            return .audit(kind, detail, parts[3].isEmpty ? nil : String(parts[3]))
        default: return nil
        }
    }
}

final class DingTalkHelperOutputParser {
    private var buffered = Data()

    func append(_ data: Data) -> [String] {
        buffered.append(data)
        var lines: [String] = []
        while let end = buffered.firstIndex(of: 10) {
            if let line = String(data: buffered[..<end], encoding: .utf8), !line.isEmpty {
                lines.append(line.hasSuffix("\r") ? String(line.dropLast()) : line)
            }
            buffered.removeSubrange(...end)
        }
        if buffered.count > 16 * 1024 { buffered.removeAll() }
        return lines
    }
}
