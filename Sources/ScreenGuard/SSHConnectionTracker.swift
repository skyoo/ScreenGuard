import Darwin
import Foundation

struct SSHPeer: Hashable {
    let address: String
    let port: Int
}

enum SSHProcessProbe {
    case running(path: String, startedAt: Date)
    case absent
    case unknown
}

struct SSHConnectionSample {
    let date: Date
    let bootUUID: String?
    let peers: Set<SSHPeer>?
    let processes: [Int32: SSHProcessProbe]
}

struct SSHConnectionRecord: Codable, Identifiable {
    enum State: String, Codable { case active, ended, unknown }
    var authentication: SSHAuthenticationEvent
    var processStartedAt: Date?
    var lastConfirmedAt: Date?
    var endedObservedAt: Date?
    var state: State = .unknown
    var id: String { authentication.id }

    var summary: String {
        let event = authentication
        let source = event.address == "<private>" ? "来源被系统隐藏" : "\(event.address):\(event.port.map(String.init) ?? "?")"
        let account = event.account == "<private>" ? "账号被系统隐藏" : NotificationText.singleLine(event.account, limit: 128)
        var text = "\(account) · \(source)\n认证时间：\(NotificationText.timestamp(event.date))\n"
        let lower = lastConfirmedAt.map { max(0, $0.timeIntervalSince(event.date)) }
        switch state {
        case .active:
            text += "仍连接（最近采样） · 已连接 \(Self.duration(lower ?? 0))"
        case .ended:
            if let lastConfirmedAt, let endedObservedAt, let lower,
               (0...120).contains(endedObservedAt.timeIntervalSince(lastConfirmedAt)) {
                text += "已结束 · 时长约 \(Self.duration(lower))～\(Self.duration(max(lower, endedObservedAt.timeIntervalSince(event.date))))"
            } else {
                text += "已结束 · 结束时间未知" + (lower.map { " · 已确认至少 \(Self.duration($0))" } ?? "")
            }
            if let endedObservedAt { text += "\n结束确认：\(NotificationText.timestamp(endedObservedAt))（采样时间）" }
        case .unknown:
            text += "当前连接状态未知" + (lower.map { " · 已确认至少 \(Self.duration($0))" } ?? " · 时长未知")
        }
        if let lastConfirmedAt { text += "\n最近连接确认：\(NotificationText.timestamp(lastConfirmedAt))" }
        return text
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let value = Int(max(0, min(seconds, 10 * 365 * 86_400)))
        if value < 60 { return "\(value) 秒" }
        if value < 3600 { return "\(value / 60) 分 \(value % 60) 秒" }
        return "\(value / 3600) 小时 \(value % 3600 / 60) 分"
    }
}

struct SSHConnectionTracker: Codable {
    private(set) var records: [SSHConnectionRecord] = []
    private(set) var initialized = false
    private(set) var checkedAt: Date?
    private(set) var readable = false

    mutating func invalidateLiveState() {
        for index in records.indices where records[index].state == .active { records[index].state = .unknown }
        readable = false
    }

    mutating func apply(events: [SSHAuthenticationEvent], sample: SSHConnectionSample, authenticatedRead: Bool) -> [SSHConnectionRecord] {
        if authenticatedRead { initialized = true }
        for event in events where event.outcome == .accepted && event.date <= sample.date {
            if let index = records.firstIndex(where: { $0.id == event.id }) {
                if records[index].authentication.processID == nil { records[index].authentication = event }
            } else { records.append(SSHConnectionRecord(authentication: event)) }
        }
        checkedAt = sample.date
        readable = sample.bootUUID != nil && sample.peers != nil
        var ended: [SSHConnectionRecord] = []
        for index in records.indices {
            var record = records[index]
            guard record.state != .ended else { continue }
            record.state = .unknown
            let event = record.authentication
            // sshd-auth is a short-lived authentication worker, not a connection lifetime witness.
            guard let pid = event.processID, pid > 0, let boot = event.bootUUID,
                  event.processPath == "/usr/sbin/sshd" || event.processPath == "/usr/libexec/sshd-session",
                  let currentBoot = sample.bootUUID, sample.date >= (record.lastConfirmedAt ?? event.date) else {
                records[index] = record; continue
            }
            var processEnded = boot != currentBoot
            if !processEnded {
                switch sample.processes[pid] ?? .unknown {
                case let .running(path, startedAt):
                    // Start time prevents PID reuse after the accepted log or after a previous sample.
                    if let expected = record.processStartedAt, expected != startedAt { processEnded = true }
                    else if path == event.processPath && startedAt <= event.date,
                            let address = IPAddress.canonical(event.address), let port = event.port,
                            sample.peers?.contains(SSHPeer(address: address, port: port)) == true {
                        record.processStartedAt = startedAt
                        record.lastConfirmedAt = sample.date
                        record.state = .active
                    }
                case .absent: processEnded = true
                case .unknown: break
                }
            }
            // An old authentication plus an absent PID alone cannot establish a sampled lifetime.
            if processEnded, record.lastConfirmedAt != nil {
                record.state = .ended
                record.endedObservedAt = sample.date
                ended.append(record)
            }
            records[index] = record
        }
        records = Array(records.filter { $0.state == .active || $0.authentication.date >= sample.date.addingTimeInterval(-30 * 86_400) }
            .sorted { $0.authentication.date > $1.authentication.date }.prefix(500))
        return ended
    }

    func report(limit: Int = 5) -> String {
        let active = records.filter { $0.state == .active }
        let time = checkedAt.map { NotificationText.timestamp($0) } ?? "尚未检查"
        var lines = ["SSH 连接时长 · 最近采样：\(time)",
                     "\(readable ? "采样已完成" : "采样未知或尚未完成") · 确认仍连接 \(active.count) 条（仅限可配对记录）"]
        lines.append("状态未知 \(records.filter { $0.state == .unknown }.count) 条 · 已结束 \(records.filter { $0.state == .ended }.count) 条")
        let ordered = active + records.filter { $0.state != .active }
        lines += ordered.prefix(limit).map(\.summary)
        if records.isEmpty { lines.append("暂无可配对的认证记录；不代表没有 SSH 连接。") }
        lines.append("从认证通过起计时，约 30 秒采样；需同时匹配启动批次、SSH 进程及来源 IP/端口。结束显示采样区间，中断超过 2 分钟时不估算结束时长。未采到的短连接、缺失日志和旧连接可能无法计算。保留最近 30 天，最多 500 条。")
        return lines.joined(separator: "\n")
    }
}

enum SSHConnectionReader {
    static func sample(events: [SSHAuthenticationEvent], records: [SSHConnectionRecord]) -> SSHConnectionSample {
        let network = SecurityCommandRunner.run("/usr/sbin/netstat", ["-an", "-p", "tcp"])
        var boot = [CChar](repeating: 0, count: 128)
        var size = boot.count
        let uuid = sysctlbyname("kern.bootsessionuuid", &boot, &size, nil, 0) == 0 ? String(cString: boot).lowercased() : nil
        let pids = Array(Set((events + records.filter { $0.state != .ended }.map(\.authentication))
            .filter { $0.outcome == .accepted }.compactMap(\.processID).filter { $0 > 0 })).sorted().prefix(1000)
        // proc_pidinfo(BSDINFO) is denied for root-owned SSH monitors. Apple's ps can
        // read their public start times without elevating ScreenGuard. Never read argv.
        let arguments = ["-p", pids.map(String.init).joined(separator: ","), "-o", "pid=,lstart="]
        let starts = pids.isEmpty ? [:] : processStartTimes(SecurityCommandRunner.run("/bin/ps", arguments, utc: true)) ?? [:]
        var processes: [Int32: SSHProcessProbe] = [:]
        for pid in pids {
            guard let start = starts[pid] else {
                let result = kill(pid, 0)
                processes[pid] = result == -1 && errno == ESRCH ? .absent : .unknown
                continue
            }
            var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { processes[pid] = .unknown; continue }
            processes[pid] = .running(path: String(cString: path), startedAt: start)
        }
        // Recheck after reading paths: a disappeared/reused PID during sampling is unknown.
        let verified = pids.isEmpty ? [:] : processStartTimes(SecurityCommandRunner.run("/bin/ps", arguments, utc: true)) ?? [:]
        for (pid, probe) in processes {
            if case let .running(_, start) = probe, verified[pid] != start { processes[pid] = .unknown }
        }
        return SSHConnectionSample(date: Date(), bootUUID: uuid, peers: peers(network), processes: processes)
    }

    static func processStartTimes(_ result: SecurityCommandResult) -> [Int32: Date]? {
        guard result.succeeded else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        formatter.isLenient = false
        var starts: [Int32: Date] = [:]
        for line in result.output.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 6, let pid = Int32(fields[0]), pid > 0, starts[pid] == nil,
                  let start = formatter.date(from: fields.dropFirst().joined(separator: " ")) else { return nil }
            starts[pid] = start
        }
        return starts
    }

    static func peers(_ result: SecurityCommandResult) -> Set<SSHPeer>? {
        guard result.succeeded, result.output.contains("Proto"), result.output.contains("Foreign Address") else { return nil }
        var peers = Set<SSHPeer>()
        for line in result.output.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.first == "tcp4" || fields.first == "tcp6" else { continue }
            guard fields.count >= 6 else { return nil }
            guard fields[5] == "ESTABLISHED" else { continue }
            guard let dot = fields[4].lastIndex(of: "."), let port = Int(fields[4][fields[4].index(after: dot)...]),
                  (1...65535).contains(port) else { return nil }
            let raw = String(fields[4][..<dot])
            let parts = raw.split(separator: "%", maxSplits: 1)
            guard let base = parts.first, let address = IPAddress.canonical(String(base)) else { return nil }
            // A scoped IPv6 peer cannot be paired with an unscoped source, but must not
            // invalidate unrelated connections in the same netstat snapshot.
            if parts.count == 2 { continue }
            peers.insert(SSHPeer(address: address, port: port))
        }
        return peers
    }
}
