import Darwin
import Foundation

enum IPAddress {
    // Exact IPs only: no DNS, wildcard, subnet or implicit trust of private networks.
    static func canonical(_ value: String) -> String? {
        var v4 = in_addr()
        if value.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &v4, &buffer, socklen_t(buffer.count)) != nil else { return nil }
            return String(cString: buffer)
        }
        var v6 = in6_addr()
        if value.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &v6, &buffer, socklen_t(buffer.count)) != nil else { return nil }
            let text = String(cString: buffer)
            if text.hasPrefix("::ffff:"), let mapped = canonical(String(text.dropFirst(7))) { return mapped }
            return text
        }
        return nil
    }
}

struct SSHRiskFinding {
    let date: Date
    let text: String
}

struct SSHRiskAnalyzer: Codable {
    private struct Failure: Codable {
        let date: Date
        let account: String
        let address: String
    }
    private(set) var initialized = false
    private var failures: [Failure] = []
    private var successfulSources: [String: Date] = [:]
    private var lastBurst: [String: Date] = [:]

    // Call with previously unseen events in chronological order. The first successful
    // query establishes source history; a baseline is not a newly observed login.
    mutating func observe(_ event: SSHAuthenticationEvent, trusted: Set<String>, historical: Bool) -> [SSHRiskFinding] {
        guard let address = IPAddress.canonical(event.address) else { return [] }
        let cutoff = event.date.addingTimeInterval(-600)
        failures.removeAll { $0.date < cutoff }
        successfulSources = successfulSources.filter { event.date.timeIntervalSince($0.value) < 90 * 86_400 }
        lastBurst = lastBurst.filter { event.date.timeIntervalSince($0.value) < 300 }
        let source = "来源 \(address)，账号 \(NotificationText.singleLine(event.account, limit: 128))"
        if event.outcome != .accepted {
            failures.append(.init(date: event.date, account: event.account, address: address))
            failures = Array(failures.suffix(10_000))
            let recent = failures.filter {
                $0.address == address && $0.date >= event.date.addingTimeInterval(-300) && $0.date <= event.date
            }
            if recent.count >= 5, lastBurst[address] == nil {
                lastBurst[address] = event.date
                return [.init(date: event.date, text: "[警告] SSH 连续失败/拒绝：\(source)，5 分钟内 \(recent.count) 条失败、无效账号或超限记录；同一次连接可能产生多条日志，请核对来源。")]
            }
            return []
        }

        let newSource = successfulSources[address] == nil
        successfulSources[address] = max(successfulSources[address] ?? .distantPast, event.date)
        if successfulSources.count > 2_000 {
            successfulSources = Dictionary(uniqueKeysWithValues: successfulSources.sorted { $0.value > $1.value }.prefix(2_000).map { ($0.key, $0.value) })
        }
        // Private account fields cannot safely be correlated with each other.
        let preceding = failures.filter {
            $0.address == address && $0.account == event.account &&
            event.account != "<private>" && $0.date <= event.date
        }
        // A successful authentication ends this account/source's failure sequence.
        failures.removeAll { $0.address == address && $0.account == event.account && $0.date <= event.date }
        if preceding.count >= 3 {
            return [.init(date: event.date, text: "[高风险] SSH 多次失败后认证成功：\(source)，10 分钟内先有 \(preceding.count) 条失败/拒绝记录，随后认证通过；请立即核对是否为本人操作，日志不能确认是否入侵。")]
        }
        if initialized, newSource, !historical, !trusted.contains(address) {
            return [.init(date: event.date, text: "[关注] SSH 新来源认证成功：\(source)，在保留的成功来源基线中首次出现；首次出现不等于恶意登录。")]
        }
        return []
    }

    mutating func finishRead(at date: Date) {
        initialized = true
        failures.removeAll { $0.date < date.addingTimeInterval(-600) }
        successfulSources = successfulSources.filter { $0.value >= date.addingTimeInterval(-90 * 86_400) }
        lastBurst = lastBurst.filter { $0.value >= date.addingTimeInterval(-300) }
    }
}
