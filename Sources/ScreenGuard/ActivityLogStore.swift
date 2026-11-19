import Combine
import Foundation

enum ActivityKind: String, Codable, CaseIterable, Hashable {
    case appStarted, appExited
    case displaySlept, displayWoke, locked, unlocked
    case sessionEntered, sessionLeft, systemSlept, systemWoke
    case sleepRequested, lockRequested, monitoringPaused, monitoringResumed
    case remoteCommand, actionFailed, securityDenied, commandRateLimited, configurationChanged
    case commandResult, duplicateCommand
    case protectionChanged, guardArmed, guardDisarmed, awayActivity
    case remoteSessionObserved, networkExposureChanged, externalVolumeMounted, securityCoverageGap
    case sshAuthenticationFailed, sshAuthenticationAccepted, sshInvalidUser, sshAttemptsExceeded
    case sshRiskDetected, securityConfigurationChanged, startupItemChanged
    case localAuthenticationFailed, sshConnectionEnded, sshLongConnection, awaySummary
    case networkChanged, bluetoothChanged, batteryChanged, batteryLow

    var title: String {
        switch self {
        case .appStarted: return "ScreenGuard 已启动"
        case .appExited: return "ScreenGuard 已退出"
        case .displaySlept: return "显示器已熄屏"
        case .displayWoke: return "显示器已亮屏"
        case .locked: return "当前会话已锁屏"
        case .unlocked: return "当前会话已解锁"
        case .sessionEntered: return "当前用户会话已切入"
        case .sessionLeft: return "当前用户会话已切出"
        case .systemSlept: return "电脑已睡眠"
        case .systemWoke: return "电脑已唤醒"
        case .sleepRequested: return "已请求熄屏"
        case .lockRequested: return "已请求锁屏"
        case .monitoringPaused: return "自动监控已暂停"
        case .monitoringResumed: return "自动监控已恢复"
        case .remoteCommand: return "收到远程命令"
        case .actionFailed: return "操作失败"
        case .securityDenied: return "安全拦截"
        case .commandRateLimited: return "命令频率受限"
        case .configurationChanged: return "配置已更新"
        case .commandResult: return "命令处理结果"
        case .duplicateCommand: return "重复命令已拦截"
        case .protectionChanged: return "系统防护状态变化"
        case .guardArmed: return "离开布防"
        case .guardDisarmed: return "已撤防"
        case .awayActivity: return "布防期间活动"
        case .remoteSessionObserved: return "远程终端会话"
        case .networkExposureChanged: return "网络监听变化"
        case .externalVolumeMounted: return "外置卷接入"
        case .securityCoverageGap: return "安全监测中断"
        case .sshAuthenticationFailed: return "SSH 认证失败"
        case .sshAuthenticationAccepted: return "SSH 认证成功"
        case .sshInvalidUser: return "SSH 无效账号请求"
        case .sshAttemptsExceeded: return "SSH 认证尝试超限"
        case .sshRiskDetected: return "SSH 登录风险"
        case .securityConfigurationChanged: return "关键安全配置变化"
        case .startupItemChanged: return "自启动项变化"
        case .localAuthenticationFailed: return "本机界面认证失败"
        case .sshConnectionEnded: return "SSH 连接结束"
        case .sshLongConnection: return "SSH 长连接提醒"
        case .awaySummary: return "离开活动汇总"
        case .networkChanged: return "网络连接变化"
        case .bluetoothChanged: return "蓝牙连接变化"
        case .batteryChanged: return "电池与充电变化"
        case .batteryLow: return "低电量提醒"
        }
    }

    var symbol: String {
        switch self {
        case .appStarted, .appExited: return "app"
        case .displaySlept, .sleepRequested: return "display"
        case .displayWoke: return "sun.max"
        case .locked, .lockRequested: return "lock"
        case .unlocked: return "lock.open"
        case .sessionEntered, .sessionLeft: return "person.crop.circle"
        case .systemSlept, .systemWoke: return "power"
        case .monitoringPaused, .monitoringResumed: return "pause.circle"
        case .remoteCommand: return "message"
        case .actionFailed: return "exclamationmark.triangle"
        case .securityDenied: return "shield.lefthalf.filled"
        case .commandRateLimited: return "timer"
        case .configurationChanged: return "gearshape"
        case .commandResult: return "checklist"
        case .duplicateCommand: return "arrow.uturn.backward"
        case .protectionChanged, .guardArmed, .guardDisarmed: return "shield"
        case .awayActivity, .securityCoverageGap: return "exclamationmark.shield"
        case .remoteSessionObserved: return "terminal"
        case .networkExposureChanged: return "network"
        case .externalVolumeMounted: return "externaldrive"
        case .sshAuthenticationFailed, .sshInvalidUser, .sshAttemptsExceeded: return "exclamationmark.shield"
        case .sshAuthenticationAccepted: return "terminal"
        case .sshRiskDetected, .securityConfigurationChanged: return "exclamationmark.shield"
        case .startupItemChanged: return "gearshape.2"
        case .localAuthenticationFailed: return "person.crop.circle.badge.exclamationmark"
        case .sshConnectionEnded, .sshLongConnection: return "terminal"
        case .awaySummary: return "shield"
        case .networkChanged: return "network"
        case .bluetoothChanged: return "antenna.radiowaves.left.and.right"
        case .batteryChanged, .batteryLow: return "battery.50percent"
        }
    }

    var category: ActivityCategory {
        switch self {
        case .networkChanged, .bluetoothChanged, .batteryChanged, .batteryLow: return .device
        case .locked, .unlocked, .sessionEntered, .sessionLeft: return .session
        case .displaySlept, .displayWoke, .systemSlept, .systemWoke: return .screen
        case .appStarted, .appExited, .sleepRequested, .lockRequested,
             .monitoringPaused, .monitoringResumed: return .action
        case .remoteCommand, .actionFailed, .securityDenied, .commandRateLimited, .configurationChanged,
             .commandResult, .duplicateCommand: return .audit
        case .protectionChanged, .guardArmed, .guardDisarmed, .awayActivity, .remoteSessionObserved,
             .networkExposureChanged, .externalVolumeMounted, .securityCoverageGap,
             .sshAuthenticationFailed, .sshAuthenticationAccepted, .sshInvalidUser, .sshAttemptsExceeded,
             .sshRiskDetected, .securityConfigurationChanged, .startupItemChanged,
             .localAuthenticationFailed, .sshConnectionEnded, .sshLongConnection, .awaySummary: return .security
        }
    }
}

enum ActivityCategory: String, CaseIterable {
    case all, session, screen, action, audit, security, device

    var title: String {
        switch self {
        case .all: return "全部"
        case .session: return "会话"
        case .screen: return "屏幕"
        case .action: return "操作"
        case .audit: return "审计"
        case .security: return "安全"
        case .device: return "设备"
        }
    }
}

enum ActivitySource: String, Codable, CaseIterable {
    case system, automatic, menu, dingTalk, app, feishu, weCom, telegram

    var title: String {
        switch self {
        case .system: return "系统"
        case .automatic: return "自动控制"
        case .menu: return "菜单"
        case .dingTalk: return "钉钉"
        case .app: return "ScreenGuard"
        case .feishu: return "飞书"
        case .weCom: return "企业微信"
        case .telegram: return "Telegram"
        }
    }
}

struct ActivityEvent: Codable, Identifiable {
    let id: UUID
    let date: Date
    let kind: ActivityKind
    let source: ActivitySource
    let detail: String?
    let actor: String?
}

final class ActivityLogStore: ObservableObject {
    static let shared = ActivityLogStore()

    @Published private(set) var events: [ActivityEvent]
    @Published private(set) var saveError: String?

    private let fileURL: URL?
    private var lastDisplay: DisplayState?
    private var lastLock: LockState?
    private var loadingFailed = false

    init(fileURL: URL? = ActivityLogStore.defaultFileURL) {
        self.fileURL = fileURL
        events = []
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            do {
                let saved = try JSONDecoder().decode([ActivityEvent].self, from: Data(contentsOf: fileURL))
                events = saved.sorted { $0.date > $1.date }
            } catch {
                loadingFailed = true
                saveError = "历史事件读取失败，已保留原文件：\(error.localizedDescription)"
            }
        }
    }

    func record(_ kind: ActivityKind, source: ActivitySource, detail: String? = nil,
                actor: String? = nil,
                at date: Date = Date()) {
        if kind.category != .audit && kind.category != .security,
           let newest = events.first, newest.kind == kind, newest.source == source,
           newest.detail == detail,
           newest.actor == actor,
           abs(date.timeIntervalSince(newest.date)) < 2 { return }
        let index = events.firstIndex { $0.date <= date } ?? events.endIndex
        events.insert(ActivityEvent(id: UUID(), date: date, kind: kind, source: source,
                                    detail: detail, actor: actor), at: index)
        let cutoff = (events.first?.date ?? date).addingTimeInterval(-90 * 24 * 3600)
        events = Array(events.filter { $0.date >= cutoff }.prefix(2000))
        flush()
    }

    func auditSummary(limit: Int = 8) -> String {
        let auditKinds: Set<ActivityKind> = [
            .remoteCommand, .actionFailed, .securityDenied,
            .commandRateLimited, .configurationChanged, .commandResult, .duplicateCommand
        ]
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        let recent = events.filter { auditKinds.contains($0.kind) }.prefix(max(1, limit))
        guard !recent.isEmpty else { return "审计：暂无记录" }
        let lines = recent.map { event in
            let actor = event.actor.map { "，账号 \($0)" } ?? ""
            let detail = event.detail.map { "：\($0)" } ?? ""
            return "\(formatter.string(from: event.date)) [\(event.source.title)] \(event.kind.title)\(detail)\(actor)"
        }
        return "最近审计：\n" + lines.joined(separator: "\n")
    }

    func securitySummary(in interval: DateInterval? = nil, limit: Int = 8) -> String {
        let recent = events.filter {
            $0.kind.category == .security && (interval == nil || ($0.date >= interval!.start && $0.date < interval!.end))
        }
        guard !recent.isEmpty else { return "系统安全事件：暂无记录（仅覆盖应用运行期间）" }
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        let lines = recent.prefix(max(1, limit)).map { event in
            "\(formatter.string(from: event.date)) \(event.kind.title)" + (event.detail.map { "：\($0)" } ?? "")
        }
        return "系统安全事件：\(recent.count) 条（最近 \(lines.count) 条）\n" + lines.joined(separator: "\n")
    }

    func observe(_ state: SystemState, at date: Date = Date()) {
        observeDisplay(state.display, at: date)
        observeLock(state.lock, at: date)
    }

    func observeDisplay(_ display: DisplayState, at date: Date = Date()) {
        guard display != .unknown else { return }
        defer { lastDisplay = display }
        guard let lastDisplay, lastDisplay != display else { return }
        if display == .asleep { record(.displaySlept, source: .system, at: date) }
        if lastDisplay == .asleep && display != .asleep { record(.displayWoke, source: .system, at: date) }
    }

    func observeLock(_ lock: LockState, at date: Date = Date()) {
        guard lock != .unknown else { return }
        defer { lastLock = lock }
        guard let lastLock, lastLock != lock else { return }
        record(lock == .locked ? .locked : .unlocked, source: .system, at: date)
    }

    private func flush() {
        guard let fileURL, !loadingFailed else { return }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try JSONEncoder().encode(events).write(to: fileURL, options: .atomic)
            _ = chmod(fileURL.path, 0o600)
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }

    private static var defaultFileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ScreenGuard", isDirectory: true)
            .appendingPathComponent("events.json")
    }
}
