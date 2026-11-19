import AppKit
import Foundation
import IOKit.pwr_mgt

enum DisplaySleepRequest: Equatable {
    case clear, active(applications: [String]), unknown
}

struct DisplaySleepRequestSample {
    let date: Date
    let request: DisplaySleepRequest
}

struct DisplaySleepRequestSnapshot {
    let date: Date
    // Nil means the query was incomplete. Empty means no display requests.
    let processIDs: Set<pid_t>?
}

enum DisplaySleepRequestReader {
    static func read() -> DisplaySleepRequestSnapshot {
        let startedAt = Date()
        var values: Unmanaged<CFDictionary>?
        let result = IOPMCopyAssertionsByProcess(&values)
        let assertions = values?.takeRetainedValue() as? [NSNumber: Any]
        return .init(date: startedAt, processIDs: result == kIOReturnSuccess ? parse(assertions) : nil)
    }

    static func parse(_ values: [NSNumber: Any]?) -> Set<pid_t>? {
        guard let values else { return nil }
        var owners = Set<pid_t>()
        for (number, rawAssertions) in values {
            guard CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue > 0,
                  number.doubleValue <= Double(Int32.max), number.doubleValue.rounded() == number.doubleValue,
                  let assertions = rawAssertions as? [[String: Any]] else { return nil }
            for assertion in assertions {
                guard let type = assertion[kIOPMAssertionTypeKey as String] as? String else { return nil }
                // Audio, downloads, user activity and system-only idle sleep do
                // not establish a display request. Do not read assertion titles.
                let displayTypes = [kIOPMAssertPreventUserIdleDisplaySleep as String, kIOPMAssertionTypeNoDisplaySleep as String]
                guard displayTypes.contains(type) else { continue }
                guard let level = assertion[kIOPMAssertionLevelKey as String] as? NSNumber,
                      CFGetTypeID(level) != CFBooleanGetTypeID(),
                      [0, 1, Double(kIOPMAssertionLevelOn)].contains(level.doubleValue) else { return nil }
                if level.intValue != 0 { owners.insert(number.int32Value) }
            }
        }
        return owners
    }
}

enum DisplaySleepRequestSelector {
    static func select(_ snapshot: DisplaySleepRequestSnapshot, rules: [DisplaySleepApplicationRule],
                       foregroundBundleID: String?, now: Date,
                       applicationForPID: (pid_t) -> String?) -> DisplaySleepRequestSample {
        let eligible = rules.filter { $0.allowBackground || $0.bundleID == foregroundBundleID }
        // A failed unrelated query cannot hold the display awake. There is no
        // global assertion fallback when no application is eligible.
        guard !eligible.isEmpty else { return .init(date: now, request: .clear) }
        guard let owners = snapshot.processIDs else { return .init(date: snapshot.date, request: .unknown) }
        let bundleIDs = Set(eligible.map(\.bundleID))
        let requested = Set(owners.compactMap(applicationForPID)).intersection(bundleIDs)
        let names = eligible.filter { requested.contains($0.bundleID) }.map(\.name).sorted()
        return .init(date: snapshot.date, request: names.isEmpty ? .clear : .active(applications: names))
    }

    @MainActor
    static func applicationBundleID(for pid: pid_t, allowed: Set<String>) -> String? {
        guard let application = NSRunningApplication(processIdentifier: pid), !application.isTerminated else { return nil }
        if let id = application.bundleIdentifier, allowed.contains(id) { return id }
        guard let bundleURL = application.bundleURL else { return nil }
        return containingApplication(at: bundleURL, allowed: allowed) { Bundle(url: $0)?.bundleIdentifier }
    }

    static func containingApplication(at url: URL, allowed: Set<String>,
                                      bundleID: (URL) -> String?) -> String? {
        // Associate nested helpers by their enclosing .app, never by an ID or
        // process-name prefix. Unattributable system brokers are not guessed.
        var current = url.standardizedFileURL.resolvingSymlinksInPath()
        for _ in 0..<16 {
            if current.pathExtension == "app", let id = bundleID(current), allowed.contains(id) { return id }
            let parent = current.deletingLastPathComponent()
            if parent == current { break }
            current = parent
        }
        return nil
    }
}

/// Governs automatic actions only. Manual/remote actions bypass this guard.
struct IdleDisplaySleepGuard {
    enum State: Equatable {
        case disabled, clear, held(applications: [String]), unknown, unavailable, sessionInactive, grace(until: Date)
        var allowsAutomaticAction: Bool {
            switch self {
            case .disabled, .clear, .unavailable, .sessionInactive: return true
            default: return false
            }
        }
        var description: String {
            switch self {
            case .disabled: return "未启用保持亮屏保护"
            case .clear: return "无符合应用规则的保持亮屏请求"
            case .held(let applications):
                let names = applications.prefix(3).joined(separator: "、")
                return "因 \(names) 保持亮屏，已暂缓自动锁屏／熄屏\(applications.count > 3 ? "（另有应用）" : "")"
            case .unknown: return "保持亮屏状态未确认，最多暂缓 30 秒"
            case .unavailable: return "保持亮屏查询不可用，已恢复按空闲策略自动控制"
            case .sessionInactive: return "当前会话不适用保持亮屏保护，自动熄屏按空闲策略执行"
            case .grace: return "保持亮屏保护已解除，重新等待空闲阈值"
            }
        }
    }
    private var wasBlocked = false
    private var clearSince: Date?
    private var unknownSince: Date?

    mutating func reset() { wasBlocked = false; clearSince = nil; unknownSince = nil }

    mutating func observe(_ sample: DisplaySleepRequestSample, enabled: Bool, idleMinutes: Int,
                         now: Date, sessionUnlocked: Bool = true) -> State {
        guard enabled else { reset(); return .disabled }
        // Locked/inactive sessions bypass both playback and its release grace.
        guard sessionUnlocked else { reset(); return .sessionInactive }
        guard (0...10).contains(now.timeIntervalSince(sample.date)), sample.request != .unknown else {
            if unknownSince == nil { unknownSince = now }
            // A clock discontinuity must not renew an indefinite unknown hold.
            guard let since = unknownSince, (0..<30).contains(now.timeIntervalSince(since)) else {
                wasBlocked = false; clearSince = nil
                return .unavailable
            }
            return .unknown
        }
        unknownSince = nil
        if case .active(let applications) = sample.request, !applications.isEmpty {
            wasBlocked = true; clearSince = nil; return .held(applications: applications)
        }
        if wasBlocked { clearSince = now; wasBlocked = false }
        if let start = clearSince {
            if now < start { clearSince = now }
            let end = (clearSince ?? now).addingTimeInterval(Double(min(120, max(1, idleMinutes))) * 60)
            if now < end { return .grace(until: end) }
            clearSince = nil
        }
        return .clear
    }
}
