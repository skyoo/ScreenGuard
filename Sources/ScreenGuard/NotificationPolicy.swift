import Combine
import Foundation

enum NotificationScene: String, Codable, CaseIterable, Identifiable {
    case daily, away, night
    var id: String { rawValue }
    var title: String {
        switch self { case .daily: return "日常"; case .away: return "离开"; case .night: return "夜间" }
    }
}

enum NotificationCategory: String, Codable, CaseIterable, Identifiable {
    case screen, unlock, authenticationFailure, ssh, configuration, otherSecurity, awaySummary, device
    var id: String { rawValue }
    var title: String {
        switch self {
        case .screen: return "普通亮屏、熄屏和会话变化"
        case .unlock: return "当前会话解锁"
        case .authenticationFailure: return "本机与 SSH 认证失败、登录风险"
        case .ssh: return "SSH 成功、连接结束与长连接提醒"
        case .configuration: return "防护、关键配置与自启动变化"
        case .otherSecurity: return "其他安全事件与监测缺口"
        case .awaySummary: return "撤防后的离开活动汇总"
        case .device: return "网络、蓝牙、电池变化"
        }
    }

    static func security(_ kind: ActivityKind?, authentication: SSHAuthenticationEvent? = nil) -> Self {
        if let authentication { return authentication.outcome == .accepted ? .ssh : .authenticationFailure }
        switch kind {
        case .sshAuthenticationFailed, .sshInvalidUser, .sshAttemptsExceeded, .localAuthenticationFailed, .sshRiskDetected:
            return .authenticationFailure
        case .sshAuthenticationAccepted, .sshConnectionEnded, .sshLongConnection: return .ssh
        case .protectionChanged, .securityConfigurationChanged, .startupItemChanged: return .configuration
        case .awaySummary: return .awaySummary
        default: return .otherSecurity
        }
    }
}

struct NotificationPreferences: Codable, Equatable {
    var nightEnabled = false
    var nightStart = 22 * 60
    var nightEnd = 8 * 60
    var rules: [String: [String: Bool]] = [:]

    func scene(at date: Date, away: Bool, calendar: Calendar = .current) -> NotificationScene {
        if away { return .away }
        guard nightEnabled, nightStart != nightEnd else { return .daily }
        let minute = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        let inWindow = nightStart < nightEnd ? (nightStart..<nightEnd).contains(minute)
            : minute >= nightStart || minute < nightEnd
        return inWindow ? .night : .daily
    }

    func allows(_ category: NotificationCategory, in scene: NotificationScene) -> Bool {
        rules[scene.rawValue]?[category.rawValue] ?? (scene != .night || category != .screen)
    }

    mutating func set(_ category: NotificationCategory, in scene: NotificationScene, enabled: Bool) {
        rules[scene.rawValue, default: [:]][category.rawValue] = enabled
    }

    mutating func recommend(_ scene: NotificationScene) {
        for category in NotificationCategory.allCases {
            set(category, in: scene, enabled: scene == .away || category != .screen)
        }
    }
}

@MainActor
final class NotificationPolicyStore: ObservableObject {
    static let shared = NotificationPolicyStore()
    private static let key = "screenGuard.notification.policy.v1"
    @Published private(set) var preferences: NotificationPreferences
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key), let saved = try? JSONDecoder().decode(NotificationPreferences.self, from: data) {
            var checked = saved
            checked.nightStart = min(1439, max(0, saved.nightStart))
            checked.nightEnd = min(1439, max(0, saved.nightEnd))
            preferences = checked
        } else { preferences = NotificationPreferences() }
    }

    func update(_ change: (inout NotificationPreferences) -> Void) {
        var next = preferences
        change(&next)
        next.nightStart = min(1439, max(0, next.nightStart)); next.nightEnd = min(1439, max(0, next.nightEnd))
        guard next != preferences else { return }
        preferences = next
        if let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: Self.key) }
    }
}
