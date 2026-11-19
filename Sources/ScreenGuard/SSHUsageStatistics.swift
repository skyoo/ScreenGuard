import Foundation

/// Totals are lower bounds from authentication to the last confirmed sample.
/// Each connection contributes independently, including concurrent connections.
struct SSHUsageStatistics {
    struct Entry: Identifiable {
        let record: SSHConnectionRecord
        let confirmedInterval: DateInterval?
        let seconds: TimeInterval
        let incomplete: Bool
        var id: String { record.id }
    }

    struct Bucket: Identifiable {
        let id: Date
        let seconds: TimeInterval
    }

    let interval: DateInterval
    let entries: [Entry]
    var confirmedSeconds: TimeInterval { entries.reduce(0) { $0 + $1.seconds } }
    var incompleteCount: Int { entries.filter(\.incomplete).count }

    init(records: [SSHConnectionRecord], interval: DateInterval, now: Date) {
        self.interval = interval
        entries = records.compactMap { record in
            let start = record.authentication.date
            guard record.authentication.outcome == .accepted, start <= now else { return nil }
            let confirmed: DateInterval?
            if let last = record.lastConfirmedAt, last >= start, last <= now {
                let end = min(last, interval.end)
                let first = max(start, interval.start)
                if end > first { confirmed = DateInterval(start: first, end: end) }
                else if last == start && start >= interval.start && start < interval.end {
                    confirmed = DateInterval(start: start, duration: 0)
                } else { confirmed = nil }
            } else { confirmed = nil }
            // A connection that started earlier belongs here only with confirmed overlap.
            guard confirmed != nil || (start >= interval.start && start < interval.end) else { return nil }
            let incomplete: Bool
            switch record.state {
            case .unknown: incomplete = true
            case .active:
                incomplete = record.lastConfirmedAt.map { !(0...90).contains(now.timeIntervalSince($0)) } ?? true
            case .ended:
                if let last = record.lastConfirmedAt, let ended = record.endedObservedAt {
                    incomplete = last < start || last > now || !(0...120).contains(ended.timeIntervalSince(last))
                } else { incomplete = true }
            }
            return Entry(record: record, confirmedInterval: confirmed, seconds: confirmed?.duration ?? 0,
                         incomplete: incomplete)
        }.sorted {
            if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
            if $0.record.authentication.date != $1.record.authentication.date {
                return $0.record.authentication.date > $1.record.authentication.date
            }
            return $0.id < $1.id
        }
    }

    func buckets(component: Calendar.Component, calendar: Calendar) -> [Bucket] {
        var result: [Bucket] = [], start = interval.start
        while start < interval.end {
            guard let next = calendar.date(byAdding: component, value: 1, to: start), next > start else { break }
            let end = min(next, interval.end)
            let seconds = entries.reduce(0.0) { total, entry in
                guard let confirmed = entry.confirmedInterval else { return total }
                return total + max(0, min(end, confirmed.end).timeIntervalSince(max(start, confirmed.start)))
            }
            result.append(Bucket(id: start, seconds: seconds))
            start = end
        }
        return result
    }
}

extension SSHConnectionTracker {
    func currentConnectionCount(at now: Date) -> Int? {
        guard readable, let checkedAt, (0...90).contains(now.timeIntervalSince(checkedAt)) else { return nil }
        return records.filter {
            $0.state == .active && $0.lastConfirmedAt.map { (0...90).contains(now.timeIntervalSince($0)) } == true
        }.count
    }
}
