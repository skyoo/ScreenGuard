import Foundation

struct AwayObservation: Codable, Identifiable {
    let id: UUID
    let date: Date
    let kind: ActivityKind
    let detail: String
}

struct AwayPeriod: Codable, Identifiable {
    let id: UUID
    let requestedAt: Date
    var startedAt: Date?
    var endedAt: Date?
    var coverageSeconds: TimeInterval = 0
    var hasUnknownCoverage = false
    var observations: [AwayObservation] = []
    var truncated = false

    func contains(_ date: Date) -> Bool {
        guard let start = startedAt else { return false }
        return date >= start && (endedAt == nil || date <= endedAt!)
    }

    func report(now: Date = Date()) -> String {
        let end = endedAt ?? now
        var lines = [endedAt == nil ? "🛡 本次离开活动" : "🛡 离开活动汇总",
                     "布防请求：\(NotificationText.timestamp(requestedAt))"]
        guard let start = startedAt else {
            lines.append("未观察到确认锁屏，本次布防未正式开始。")
            if let endedAt { lines.append("结束时间：\(NotificationText.timestamp(endedAt))") }
            return lines.joined(separator: "\n")
        }
        lines += ["生效时间：\(NotificationText.timestamp(start))",
                  "\(endedAt == nil ? "截至时间" : "撤防时间")：\(NotificationText.timestamp(end))",
                  "离开跨度：\(UsageStore.formatDuration(max(0, end.timeIntervalSince(start))))",
                  "有效采样覆盖约：\(UsageStore.formatDuration(coverageSeconds))"]
        func count(_ kinds: Set<ActivityKind>) -> Int { observations.filter { kinds.contains($0.kind) }.count }
        lines.append("亮屏 \(count([.displayWoke])) 次；解锁 \(count([.unlocked])) 次")
        lines.append("本机认证失败日志 \(count([.localAuthenticationFailed])) 条；SSH 失败日志 \(count([.sshAuthenticationFailed, .sshInvalidUser, .sshAttemptsExceeded])) 条")
        lines.append("新 SSH 认证成功 \(count([.sshAuthenticationAccepted])) 条；连接结束 \(count([.sshConnectionEnded])) 条")
        lines.append("配置与防护变化 \(count([.configurationChanged, .protectionChanged, .securityConfigurationChanged, .startupItemChanged])) 条；外部卷挂载 \(count([.externalVolumeMounted])) 次")
        if hasUnknownCoverage || observations.contains(where: { [.systemSlept, .securityCoverageGap].contains($0.kind) }) {
            lines.append("覆盖存在缺口：睡眠、进程中断、状态未知或采样间隔过长期间无法确认活动。")
        }
        if truncated { lines.append("事件已超过 200 条，以上仅为保留事件的计数。") }
        if !observations.isEmpty {
            lines.append("最近事件：")
            lines += observations.sorted { $0.date > $1.date }.prefix(8).map {
                "\(NotificationText.timestamp($0.date)) \($0.kind.title)\($0.detail.isEmpty ? "" : "：\($0.detail)")"
            }
        } else { lines.append("采集范围内暂无上述活动记录。") }
        lines.append("按事件发生时间归属，迟到日志可补录；日志条数不等于输入密码次数，不能据此判断操作者身份。")
        return lines.joined(separator: "\n")
    }
}

struct AwaySessionTracker: Codable {
    private(set) var periods: [AwayPeriod] = []
    private var lastSampleAt: Date?
    private var lastSampleKnown = false
    var current: AwayPeriod? { periods.last(where: { $0.endedAt == nil }) }
    var lastCompleted: AwayPeriod? { periods.last(where: { $0.endedAt != nil }) }
    var history: [AwayPeriod] { periods.reversed() }
    // Heartbeats are process-local; restoring a serialized heartbeat must never bridge a restart.
    private enum CodingKeys: String, CodingKey { case periods }

    mutating func request(lock: LockState, at date: Date = Date()) {
        guard current == nil else { return }
        periods.append(AwayPeriod(id: UUID(), requestedAt: date, startedAt: lock == .locked ? date : nil))
        lastSampleAt = nil; lastSampleKnown = false
        prune(now: date)
    }

    mutating func restart() {
        if let index = periods.lastIndex(where: { $0.endedAt == nil }) { periods[index].hasUnknownCoverage = true }
        lastSampleAt = nil; lastSampleKnown = false
    }

    @discardableResult
    mutating func sample(_ state: SystemState, active: Bool, at date: Date = Date()) -> Bool {
        guard let index = periods.lastIndex(where: { $0.endedAt == nil }) else { return false }
        if periods[index].startedAt == nil, active, state.lock == .locked { periods[index].startedAt = date }
        let known = active && state.lock != .unknown && state.display != .unknown
        var newGap = false
        if periods[index].startedAt != nil {
            if let last = lastSampleAt {
                let elapsed = date.timeIntervalSince(last)
                if elapsed >= 0 && elapsed <= 12 && lastSampleKnown && known { periods[index].coverageSeconds += elapsed }
                else if elapsed > 12 || (lastSampleKnown && !known) || elapsed < 0 {
                    periods[index].hasUnknownCoverage = true; newGap = true
                }
            }
            if !known { periods[index].hasUnknownCoverage = true }
        }
        lastSampleAt = date; lastSampleKnown = known
        return newGap
    }

    mutating func ingest(_ events: [ActivityEvent]) {
        let included: Set<ActivityKind> = [.displayWoke, .unlocked, .localAuthenticationFailed,
            .sshAuthenticationFailed, .sshInvalidUser, .sshAttemptsExceeded, .sshAuthenticationAccepted,
            .sshConnectionEnded, .configurationChanged, .protectionChanged, .securityConfigurationChanged,
            .startupItemChanged, .externalVolumeMounted, .securityCoverageGap, .systemSlept, .systemWoke]
        for index in periods.indices {
            var seen = Set(periods[index].observations.map(\.id))
            for event in events.reversed() where included.contains(event.kind) && periods[index].contains(event.date) && !seen.contains(event.id) {
                // A workspace notification and state sampling can describe the same screen transition.
                if [.displayWoke, .unlocked].contains(event.kind), periods[index].observations.contains(where: {
                    $0.kind == event.kind && abs($0.date.timeIntervalSince(event.date)) < 1
                }) { continue }
                guard periods[index].observations.count < 200 else { periods[index].truncated = true; continue }
                periods[index].observations.append(AwayObservation(id: event.id, date: event.date, kind: event.kind,
                    detail: NotificationText.singleLine(event.detail ?? "", limit: 180)))
                seen.insert(event.id)
            }
        }
    }

    @discardableResult
    mutating func finish(at date: Date = Date()) -> AwayPeriod? {
        guard let index = periods.lastIndex(where: { $0.endedAt == nil }) else { return nil }
        periods[index].endedAt = max(date, periods[index].startedAt ?? periods[index].requestedAt)
        lastSampleAt = nil; lastSampleKnown = false
        let result = periods[index]
        prune(now: date)
        return result
    }

    func wasAway(at date: Date) -> Bool { periods.contains { $0.contains(date) } }
    mutating func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-90 * 86_400)
        periods = periods.filter { $0.endedAt == nil || $0.endedAt! >= cutoff }
        let open = periods.filter { $0.endedAt == nil }
        periods = Array(periods.filter { $0.endedAt != nil }.suffix(max(0, 30 - open.count))) + open
    }
}
