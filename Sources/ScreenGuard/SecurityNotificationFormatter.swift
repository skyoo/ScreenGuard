import Foundation

// Optional fields preserve queued notifications written by earlier versions.
struct PendingSecurityAlert: Codable, Identifiable {
    let id: UUID
    let date: Date
    let text: String
    var kind: ActivityKind? = nil
    var authentication: SSHAuthenticationEvent? = nil
    var historical: Bool? = nil
    var scene: NotificationScene? = nil
    var category: NotificationCategory? = nil

    var priority: Int {
        switch kind {
        case .sshRiskDetected: return text.hasPrefix("[高风险]") ? 3 : 2
        case .securityConfigurationChanged, .startupItemChanged, .securityCoverageGap: return 1
        default: return 0
        }
    }
}

enum NotificationText {
    static func timestamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss ZZZZZ"
        return formatter.string(from: date)
    }

    static func singleLine(_ text: String, limit: Int = 400) -> String {
        let clean = text.components(separatedBy: .controlCharacters).joined(separator: " ")
        return clean.count > limit ? String(clean.prefix(limit)) + "…" : clean
    }

    static func screenStatus(_ state: SystemState, sessionActive: Bool, policy: String,
                             current: Bool = false, at date: Date = Date(),
                             previous: ScreenStatusSnapshot? = nil, lockDuration: TimeInterval? = nil,
                             wakeAt: Date? = nil) -> String {
        var title = current ? "🖥 当前屏幕状态" : "🖥 屏幕与会话状态变化"
        if !current, let previous {
            if previous.lock == .unlocked && state.lock == .locked {
                title = state.display == .awake ? "🔒 已锁屏 · 屏幕仍亮着" : "🔒 已锁屏"
            } else if previous.lock == .locked && state.lock == .unlocked {
                title = wakeAt == nil ? "🔓 已解锁" : "🔓 屏幕亮起并已解锁"
                if let lockDuration { title += " · 本次锁屏约 \(duration(lockDuration))" }
            } else if previous.display != .unknown && previous.display != state.display {
                switch state.display {
                case .awake: title = state.lock == .locked ? "🖥 屏幕已亮起 · 仍处于锁屏" : "🖥 屏幕已亮起"
                case .asleep: title = state.lock == .unlocked ? "🌙 已熄屏 · 当前未锁屏" : "🌙 已熄屏"
                case .partiallyAsleep: title = "🖥 部分显示器已熄屏"
                case .unknown: break
                }
            } else if previous.sessionActive != sessionActive {
                title = sessionActive ? "👤 当前用户会话已切入" : "👤 当前用户会话已切出"
            }
        }
        var lines = [title, "状态时间：\(timestamp(date))", "显示器：\(state.displayDescription)", "会话：\(state.lockDescription)"]
        if !current, let wakeAt, state.lock == .unlocked, date >= wakeAt {
            lines.append("亮屏时间：\(timestamp(wakeAt))")
            lines.append("亮屏后约 \(duration(date.timeIntervalSince(wakeAt)))解锁")
        }
        if current || previous == nil || previous?.sessionActive != sessionActive {
            lines.append("当前用户会话：\(sessionActive ? "已切入" : "已切出")")
        }
        if current { lines.append("自动控制：\(policy)") }
        return lines.joined(separator: "\n")
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        let value = Int(max(0, min(seconds, 365 * 86_400)).rounded())
        if value < 60 { return "\(value) 秒" }
        if value < 3_600 { return "\(value / 60) 分 \(value % 60) 秒" }
        return "\(value / 3_600) 小时 \(value % 3_600 / 60) 分"
    }
}

enum SecurityNotificationFormatter {
    private struct GroupKey: Hashable {
        let kind: ActivityKind?
        let outcome: SSHAuthenticationOutcome?
        let address: String?
        let account: String?
        let method: String?
        let historical: Bool
        let scene: NotificationScene?
        let text: String?
    }

    static func message(_ alerts: [PendingSecurityAlert], timeZone: TimeZone = .current) -> String {
        guard !alerts.isEmpty else { return "系统安全：暂无待发送事件" }
        var order: [GroupKey] = []
        var groups: [GroupKey: [PendingSecurityAlert]] = [:]
        for alert in alerts {
            let auth = alert.authentication
            let key = GroupKey(kind: alert.kind, outcome: auth?.outcome, address: auth?.address,
                               account: auth?.account, method: auth?.method, historical: alert.historical == true, scene: alert.scene,
                               text: auth == nil ? alert.text : nil)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(alert)
        }
        let only = order.count == 1 ? alerts.first : nil
        var title = only.map { heading($0) } ?? "⚠️ 系统安全提醒"
        if alerts.allSatisfy({ $0.historical == true }) { title += " · 历史补录" }
        var sections = [title]
        if order.count > 1 { sections.append("本条包含 \(alerts.count) 条日志事件，合并为 \(order.count) 组") }
        var suggestions: [String] = []
        for key in order {
            guard let group = groups[key], let first = group.first else { continue }
            var lines: [String] = []
            if order.count > 1 { lines.append(heading(first)) }
            if let scene = first.scene { lines.append("通知场景：\(scene.title)") }
            if first.historical == true && order.count > 1 { lines.append("记录：历史补录") }
            let dates = group.map { $0.authentication?.date ?? $0.date }.sorted()
            if let start = dates.first, let end = dates.last {
                lines.append("发生时间：\(NotificationText.timestamp(start, timeZone: timeZone))")
                if group.count > 1 && end > start {
                    lines.append("最近一次：\(NotificationText.timestamp(end, timeZone: timeZone))")
                }
            }
            if let auth = first.authentication {
                lines.append("来源：\(auth.address == "<private>" ? "系统已隐藏" : NotificationText.singleLine(auth.address))")
                lines.append("账号：\(auth.account == "<private>" ? "系统已隐藏" : NotificationText.singleLine(auth.account))")
                if let method = auth.method { lines.append("认证方式：\(methodTitle(method))") }
                if group.count > 1 { lines.append("事件数：\(group.count) 条") }
                switch auth.outcome {
                case .failed:
                    lines.append("结果：认证未通过（日志确认）")
                case .accepted:
                    lines.append("结果：认证已通过（日志确认，不代表已打开终端）")
                case .invalidUser:
                    lines.append("结果：请求使用无效账号，未记录认证成功")
                case .attemptsExceeded:
                    lines.append("结果：该连接的认证尝试次数超限")
                }
            } else if first.kind == .awaySummary {
                lines.append(String(first.text.prefix(4000)))
            } else {
                let limit = first.kind == .securityConfigurationChanged || first.kind == .startupItemChanged ? 1_600 : 500
                lines.append("详情：\(NotificationText.singleLine(first.text, limit: limit))")
                if group.count > 1 { lines.append("事件数：\(group.count) 条") }
            }
            sections.append(lines.joined(separator: "\n"))
            if let suggestion = suggestion(first), !suggestions.contains(suggestion) { suggestions.append(suggestion) }
        }
        if !suggestions.isEmpty { sections.append("建议：" + suggestions.joined(separator: "\n")) }
        let hasSSH = alerts.contains { $0.authentication != nil }
        sections.append(hasSSH ? "查询：发送“登录尝试”或“安全记录”。" : "查询：发送“安全”或“安全记录”。")
        let message = sections.joined(separator: "\n\n")
        // Leave room for the JSON envelope and secret in the helper's bounded input.
        guard message.utf8.count > 10_000 else { return message }
        var limited = ""
        for character in message {
            if limited.utf8.count + String(character).utf8.count > 9_500 { break }
            limited.append(character)
        }
        return limited + "\n\n部分详情已省略，发送“安全记录”查看。"
    }

    private static func heading(_ alert: PendingSecurityAlert) -> String {
        if let auth = alert.authentication {
            return (auth.outcome == .accepted ? "🔐 " : "⚠️ ") + auth.outcome.title
        }
        switch alert.kind {
        case .awaySummary: return "🛡 离开活动汇总"
        case .awayActivity: return "⚠️ 布防期间检测到活动"
        case .securityCoverageGap: return "⚠️ 安全监测中断"
        case .protectionChanged: return "🛡 系统防护状态变化"
        case .networkExposureChanged: return "🌐 网络监听发生变化"
        case .remoteSessionObserved: return "🌐 新观察到远程终端会话"
        case .externalVolumeMounted: return "💾 布防期间外部卷挂载"
        case .sshRiskDetected: return "🚨 SSH 登录风险提醒"
        case .securityConfigurationChanged: return "⚠️ 关键安全配置发生变化"
        case .startupItemChanged: return "⚠️ 自启动项发生变化"
        case .localAuthenticationFailed: return "⚠️ 本机登录/锁屏验证失败"
        case .sshLongConnection: return "⏱ SSH 长连接提醒"
        case .sshConnectionEnded: return "🔌 SSH 连接已结束（采样确认）"
        default: return "🛡 系统安全事件"
        }
    }

    private static func methodTitle(_ method: String) -> String {
        switch method {
        case "password": return "密码"
        case "publickey": return "SSH 密钥"
        case "keyboard-interactive", "keyboard-interactive/pam": return "交互式认证"
        case "none": return "未提供认证凭据"
        default: return NotificationText.singleLine(method, limit: 64)
        }
    }

    private static func suggestion(_ alert: PendingSecurityAlert) -> String? {
        if alert.authentication != nil { return "核对来源和账号；非本人操作时检查远程登录配置及允许用户。" }
        switch alert.kind {
        case .awayActivity: return "核对是否为本人返回；亮屏可能由系统或外设触发，回来后可发送“撤防”。"
        case .securityCoverageGap: return "打开本机“系统安全”查看监测状态；中断期间的活动无法确认。"
        case .protectionChanged: return "发送“安全”核对当前防护状态，需要时在系统设置中调整。"
        case .networkExposureChanged, .remoteSessionObserved: return "核对新增服务或会话是否由本人开启；监听变化不代表已发生入侵。"
        case .externalVolumeMounted: return "核对是否连接了外置存储或挂载了磁盘映像。"
        case .sshRiskDetected: return "核对来源、账号和认证时间；可信来源仍会触发连续失败或失败后成功提醒。"
        case .securityConfigurationChanged, .startupItemChanged: return "核对是否为本人安装或配置变更；本机“系统安全”可查看覆盖范围和自启动清单。"
        case .localAuthenticationFailed: return "核对是否为本人操作；普通认证拒绝不能直接认定密码错误或入侵。发送“界面登录”查看采集状态。"
        default: return nil
        }
    }
}
