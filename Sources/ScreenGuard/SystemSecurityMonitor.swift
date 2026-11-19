import AppKit
import Combine
import Foundation

@MainActor
final class SystemSecurityMonitor: ObservableObject {
    static let shared = SystemSecurityMonitor()

    @Published private(set) var settingObservations: [SecuritySettingObservation] = []
    @Published private(set) var settingsCheckedAt: Date?
    @Published private(set) var expectations = SecurityExpectationPreferences()
    private var settingsBaseline = SecuritySettingsBaseline()
    @Published private(set) var protections: [String: ProtectionStatus] = [:]
    @Published private(set) var protectionCheckedAt: Date?
    @Published private(set) var networkCheckedAt: Date?
    @Published private(set) var remoteSessions: [RemoteTerminalSession]?
    @Published private(set) var listeners: [TCPListener]?
    @Published private(set) var isScanning = false
    @Published private(set) var away = AwayGuard()
    @Published private(set) var awaySessions = AwaySessionTracker()
    let notificationPolicy: NotificationPolicyStore
    private var subscriptions = Set<AnyCancellable>()
    private var lastAwaySave = Date.distantPast
    @Published private(set) var pendingCount = 0
    @Published private(set) var notificationResult = "尚无安全通知"
    @Published private(set) var authenticationStatus = "尚未检查"
    @Published private(set) var authenticationCheckedAt: Date?
    @Published private(set) var authenticationEvents: [SSHAuthenticationEvent] = []
    @Published private(set) var trustedSSHAddresses: [String] = []
    @Published private(set) var configurationCheckedAt: Date?
    @Published private(set) var configurationObservations: [ConfigurationObservation] = []
    @Published private(set) var startupSignatures: [String: String] = [:]
    @Published private(set) var localAuthenticationStatus = "尚未检查"
    @Published private(set) var localAuthenticationCheckedAt: Date?
    @Published private(set) var localAuthenticationEvents: [LocalAuthenticationEvent] = []
    @Published private(set) var sshConnections = SSHConnectionTracker()
    @Published private(set) var longSSHReminders = SSHLongConnectionReminders()
    @Published var alertsEnabled: Bool {
        didSet {
            defaults.set(alertsEnabled, forKey: Keys.alerts)
            guard oldValue != alertsEnabled else { return }
            activity.record(.configurationChanged, source: .menu,
                            detail: alertsEnabled ? "系统安全通知已开启" : "系统安全通知已关闭")
            if !alertsEnabled { pendingAlerts.removeAll(); persistAlerts() }
        }
    }

    private enum Keys {
        static let protections = "screenGuard.security.protections"
        static let armedAt = "screenGuard.security.armedAt"
        static let alerts = "screenGuard.security.alerts"
        static let pendingAlerts = "screenGuard.security.pendingAlerts"
        static let authenticationSeen = "screenGuard.security.sshSeen"
        static let authenticationCursor = "screenGuard.security.sshCursor"
        static let authenticationEvents = "screenGuard.security.sshEvents"
        static let sshRisk = "screenGuard.security.sshRisk.v1"
        static let trustedSSHAddresses = "screenGuard.security.trustedSSHAddresses"
        static let configuration = "screenGuard.security.configuration.v1"
        static let localAuthentication = "screenGuard.security.localAuthentication.v1"
        static let sshConnections = "screenGuard.security.sshConnections.v1"
    }
    private let defaults: UserDefaults
    private let activity: ActivityLogStore
    private let notificationAvailable: () -> Bool
    private let sendNotification: (String, @escaping (String?) -> Void) -> Void
    private var knownProtections: [String: ProtectionStatus] = [:]
    private var knownSessions: Set<RemoteTerminalSession>?
    private var knownListeners: Set<TCPListener>?
    private var pendingAlerts: [PendingSecurityAlert] = []
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var notificationWork: DispatchWorkItem?
    private var sending = false
    private var deliveryBatchIDs: [UUID] = []
    private var retryAfter = Date.distantPast
    private var lastAlertAt: [String: Date] = [:]
    private var started = false
    private var lastScanStartedAt = Date.distantPast
    private var authenticationSeen: [String: Date] = [:]
    private var authenticationCursor: Date?
    private var authenticationReadable: Bool?
    private var sshRisk = SSHRiskAnalyzer()
    private var configurationBaseline = SecurityConfigurationBaseline()
    private struct LocalHistory: Codable {
        var events: [LocalAuthenticationEvent] = []
        var seen: [String: Date] = [:]
        var cursor: Date?
    }
    private var localHistory = LocalHistory()
    private var localAuthenticationReadable: Bool?
    private let startedAt = Date()

    init(defaults: UserDefaults = .standard, activity: ActivityLogStore = .shared,
         notificationAvailable: (() -> Bool)? = nil,
         sendNotification: ((String, @escaping (String?) -> Void) -> Void)? = nil) {
        self.defaults = defaults
        self.activity = activity
        notificationPolicy = NotificationPolicyStore(defaults: defaults)
        if let data = defaults.data(forKey: "screenGuard.security.awayPeriods.v1"),
           var saved = try? JSONDecoder().decode(AwaySessionTracker.self, from: data) {
            saved.restart(); saved.prune(now: Date()); awaySessions = saved
        }
        self.notificationAvailable = notificationAvailable ?? { OutboundNotification.available }
        self.sendNotification = sendNotification ?? { text, completion in OutboundNotification.send(.security(text), completion: completion) }
        deliveryBatchIDs = (defaults.stringArray(forKey: "screenGuard.security.deliveryBatchIDs") ?? []).compactMap(UUID.init(uuidString:))
        if let data = defaults.data(forKey: "screenGuard.security.sshLongReminders.v1"),
           var saved = try? JSONDecoder().decode(SSHLongConnectionReminders.self, from: data) {
            saved.hours = min(168, max(1, saved.hours)); longSSHReminders = saved
        }
        if let data = defaults.data(forKey: "screenGuard.security.expectations.v1"),
           var saved = try? JSONDecoder().decode(SecurityExpectationPreferences.self, from: data) {
            saved.maximumPasswordDelaySeconds = min(86_400, max(0, saved.maximumPasswordDelaySeconds)); expectations = saved
        }
        if let data = defaults.data(forKey: "screenGuard.security.settingsBaseline.v1"),
           let saved = try? JSONDecoder().decode(SecuritySettingsBaseline.self, from: data) { settingsBaseline = saved }
        alertsEnabled = defaults.object(forKey: Keys.alerts) as? Bool ?? true
        if let data = defaults.data(forKey: Keys.protections),
           let previous = try? JSONDecoder().decode([String: ProtectionStatus].self, from: data) {
            knownProtections = previous
        }
        if let data = defaults.data(forKey: Keys.pendingAlerts),
           let previous = try? JSONDecoder().decode([PendingSecurityAlert].self, from: data) {
            pendingAlerts = Array(previous.suffix(50))
            pendingCount = pendingAlerts.count
        }
        authenticationCursor = defaults.object(forKey: Keys.authenticationCursor) as? Date
        if let data = defaults.data(forKey: Keys.authenticationSeen),
           let previous = try? JSONDecoder().decode([String: Date].self, from: data) {
            authenticationSeen = previous
        }
        if let data = defaults.data(forKey: Keys.authenticationEvents),
           let previous = try? JSONDecoder().decode([SSHAuthenticationEvent].self, from: data) {
            authenticationEvents = Array(previous.prefix(500))
        }
        trustedSSHAddresses = Array(Set((defaults.stringArray(forKey: Keys.trustedSSHAddresses) ?? [])
            .compactMap(IPAddress.canonical))).sorted()
        if let data = defaults.data(forKey: Keys.sshRisk),
           let previous = try? JSONDecoder().decode(SSHRiskAnalyzer.self, from: data) {
            sshRisk = previous
        } else if let authenticationCursor {
            // Upgrade an existing installation without relabeling known sources as new.
            for event in authenticationEvents.sorted(by: { $0.date < $1.date }) {
                _ = sshRisk.observe(event, trusted: [], historical: true)
            }
            sshRisk.finishRead(at: authenticationCursor)
        }
        if let data = defaults.data(forKey: Keys.configuration),
           let previous = try? JSONDecoder().decode(SecurityConfigurationBaseline.self, from: data) {
            configurationBaseline = previous
        }
        if let data = defaults.data(forKey: Keys.localAuthentication),
           let previous = try? JSONDecoder().decode(LocalHistory.self, from: data) {
            localHistory = previous
            localAuthenticationEvents = previous.events
        }
        if let data = defaults.data(forKey: Keys.sshConnections),
           var previous = try? JSONDecoder().decode(SSHConnectionTracker.self, from: data) {
            previous.invalidateLiveState()
            sshConnections = previous
        }
    }

    private func persistAway() {
        if let data = try? JSONEncoder().encode(awaySessions) { defaults.set(data, forKey: "screenGuard.security.awayPeriods.v1") }
        lastAwaySave = Date()
    }

    func configureLongSSHReminders(enabled: Bool, hours: Int) {
        let clamped = min(168, max(1, hours))
        guard longSSHReminders.enabled != enabled || longSSHReminders.hours != clamped else { return }
        longSSHReminders.enabled = enabled; longSSHReminders.hours = clamped
        persistLongSSHReminders()
        activity.record(.configurationChanged, source: .menu, detail: "SSH 长连接提醒：\(enabled ? "开启" : "关闭")，阈值 \(clamped) 小时")
    }

    private func persistLongSSHReminders() {
        if let data = try? JSONEncoder().encode(longSSHReminders) { defaults.set(data, forKey: "screenGuard.security.sshLongReminders.v1") }
    }

    var securitySettings: [SecuritySettingObservation] {
        SecuritySetting.allCases.map { setting in
            if let protection = ProtectionCheck(rawValue: setting.rawValue) {
                let value: SecurityActualValue
                switch protections[protection.rawValue] ?? .unknown {
                case .enabled: value = .enabled
                case .disabled: value = .disabled
                case .unknown: value = .unknown
                }
                return SecuritySettingObservation(setting: setting, value: value)
            }
            return settingObservations.first { $0.setting == setting } ?? .init(setting: setting, value: .unknown)
        }
    }

    func updateExpectations(_ update: (inout SecurityExpectationPreferences) -> Void) {
        var value = expectations; update(&value)
        value.maximumPasswordDelaySeconds = min(86_400, max(0, value.maximumPasswordDelaySeconds))
        expectations = value
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: "screenGuard.security.expectations.v1") }
        activity.record(.configurationChanged, source: .menu, detail: "系统安全期望状态已更新；仅比较，不修改系统配置")
    }

    var settingsReport: String {
        let time = settingsCheckedAt.map { NotificationText.timestamp($0) } ?? "尚未检查"
        let rows = securitySettings.map { observation -> String in
            let mode = expectations.mode(for: observation.setting)
            let expected = observation.setting == .passwordDelay && mode != .ignore
                ? "不超过 \(expectations.maximumPasswordDelaySeconds) 秒" : mode.title
            return "\(observation.setting.title)：\(observation.value.title)；\(expected)；\(expectations.comparison(observation).title)"
        }
        let postureTime = protectionCheckedAt.map { NotificationText.timestamp($0) } ?? "尚未检查"
        return (["安全设置检查", "防护采样：\(postureTime)", "访问/锁屏采样：\(time)"] + rows
            + ["服务配置不等于公网可达；偏好未知时需在系统设置中核对，延迟只在要求密码开启时有效；检查不会修改系统配置。"]).joined(separator: "\n")
    }

    func syncAway() {
        awaySessions.ingest(activity.events)
        persistAway()
    }

    func awayReport(previous: Bool = false) -> String {
        syncAway()
        return (previous ? awaySessions.lastCompleted : awaySessions.current)?.report()
            ?? (previous ? "暂无已结束的离开记录" : "当前没有离开布防记录")
    }

    func notificationScene(at date: Date) -> NotificationScene {
        let inPeriod = awaySessions.periods.contains { date >= $0.requestedAt && ($0.endedAt == nil || date <= $0.endedAt!) }
        return notificationPolicy.preferences.scene(at: date, away: inPeriod)
    }

    func allowsStateNotification(_ category: NotificationCategory, at date: Date) -> Bool {
        let scene = notificationScene(at: date)
        let enabled = (defaults.object(forKey: "screenGuard.notification.stateChanges") as? Bool ?? true)
            || (scene == .away && alertsEnabled)
        return enabled && notificationPolicy.preferences.allows(category, in: scene)
    }

    private func pruneAlerts() {
        pendingAlerts.removeAll { alert in
            !notificationPolicy.preferences.allows(alert.category ?? .security(alert.kind, authentication: alert.authentication),
                in: alert.scene ?? notificationScene(at: alert.date))
        }
        persistAlerts()
    }

    func start() {
        guard !started else { return }
        started = true
        subscriptions.insert(activity.$events.dropFirst().debounce(for: .milliseconds(200), scheduler: DispatchQueue.main).sink { [weak self] _ in
            Task { @MainActor in self?.syncAway() }
        })
        subscriptions.insert(notificationPolicy.$preferences.dropFirst().sink { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.activity.record(.configurationChanged, source: .menu, detail: "通知场景规则已更新")
                self.pruneAlerts()
            }
        })
        if let armedAt = defaults.object(forKey: Keys.armedAt) as? Date {
            // A stopped process cannot attest to events during the gap. Require a new observed lock.
            away.arm(lock: .unknown, at: armedAt)
            if awaySessions.current == nil { awaySessions.request(lock: .unknown, at: armedAt) }
            awaySessions.restart()
            persistAway()
            record(.securityCoverageGap, "布防监测曾中断；已恢复为等待锁屏，停止运行期间的活动未知", notify: true)
        }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: nil) { [weak self] notification in
                guard let url = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
                Task { @MainActor in self?.observeVolume(url) }
            })
        scanNow()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.scanNow(full: false); self?.flushAlerts() }
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
        queueDelivery()
    }

    deinit {
        timer?.invalidate()
        notificationWork?.cancel()
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    func scanNow(full: Bool = true) {
        guard !isScanning, Date().timeIntervalSince(lastScanStartedAt) >= 5 else { return }
        isScanning = true
        lastScanStartedAt = Date()
        let includeProtections = full || Date().timeIntervalSince(protectionCheckedAt ?? .distantPast) >= 300
        let includeConfiguration = full || Date().timeIntervalSince(configurationCheckedAt ?? .distantPast) >= 60
        let authenticationSince = sshConnections.initialized
            ? max(Date().addingTimeInterval(-86_400), (authenticationCursor ?? .distantPast).addingTimeInterval(-120))
            : Date().addingTimeInterval(-86_400)
        let localSince = max(Date().addingTimeInterval(-3_600), (localHistory.cursor ?? .distantPast).addingTimeInterval(-120))
        let connectionRecords = sshConnections.records
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let scan = SystemSecurityReader.scan(includeProtections: includeProtections, authenticationSince: authenticationSince,
                                                  includeConfiguration: includeConfiguration, localAuthenticationSince: localSince,
                                                  connectionRecords: connectionRecords)
            Task { @MainActor [weak self] in self?.apply(scan) }
        }
    }

    func arm(lock: LockState, source: ActivitySource = .menu) {
        guard away.requestedAt == nil else { return }
        away.arm(lock: lock)
        awaySessions.request(lock: lock, at: away.requestedAt ?? Date())
        persistAway()
        defaults.set(away.requestedAt, forKey: Keys.armedAt)
        activity.record(.guardArmed, source: source, detail: away.title)
    }

    func disarm(source: ActivitySource = .menu) {
        guard away.requestedAt != nil else { return }
        syncAway()
        let completed = awaySessions.finish()
        persistAway()
        away.disarm()
        defaults.removeObject(forKey: Keys.armedAt)
        activity.record(.guardDisarmed, source: source)
        if let completed {
            let report = completed.report()
            activity.record(.awaySummary, source: source, detail: report)
            enqueueAlert(report, kind: .awaySummary, category: .awaySummary, scene: .away)
        }
    }

    func observe(_ state: SystemState) {
        let wasActive = away.active
        // State notifications share the existing 30-second wake/unlock merge path.
        for event in away.observe(state) { record(.awayActivity, event, notify: false) }
        if awaySessions.sample(state, active: away.active) {
            record(.securityCoverageGap, "离开期间采样中断或状态未知，该时段不计入有效覆盖", notify: false)
        }
        if Date().timeIntervalSince(lastAwaySave) >= 30 { persistAway() }
        if !wasActive && away.active {
            activity.record(.guardArmed, source: .system, detail: "已观察到锁屏，离开布防正式生效")
        }
    }

    func sleep() {
        awaySessions.restart()
        persistAway()
    }

    func wake() {
        // Refresh network baselines after wake; the process cannot sample while the Mac sleeps.
        scanNow(full: false)
    }

    func report() -> String {
        let postureTime = protectionCheckedAt.map { $0.formatted(date: .abbreviated, time: .standard) } ?? "尚未检查"
        let networkTime = networkCheckedAt.map { $0.formatted(date: .abbreviated, time: .standard) } ?? "尚未检查"
        var lines = ["系统安全 · \(away.title)", "防护检查：\(postureTime)"]
        lines += ProtectionCheck.allCases.map { "\($0.title)：\((protections[$0.rawValue] ?? .unknown).title)" }
        lines.append("会话与端口采样：\(networkTime)")
        if let remoteSessions {
            lines.append("远程终端会话：\(remoteSessions.count) 个（登录会话记录）")
            lines += remoteSessions.prefix(5).map(\.summary)
        } else { lines.append("远程终端会话：未知，查询失败或不可用") }
        if let listeners {
            lines.append("非回环 TCP 监听：\(listeners.count) 个地址/端口")
            lines += listeners.prefix(12).map(\.summary)
        } else { lines.append("非回环 TCP 监听：未知，查询失败或不可用") }
        lines.append(authenticationSummary)
        lines.append(localAuthenticationSummary)
        lines.append(sshConnectionSummary)
        lines.append(configurationSummary)
        lines.append(settingsReport)
        lines.append("会话与端口仅为观察线索，不能据此确认入侵或公网可达。监测仅覆盖应用运行期间。")
        if pendingCount > 0 { lines.append("待发送安全通知：\(pendingCount) 条") }
        return lines.joined(separator: "\n")
    }

    func sendReport() {
        guard notificationAvailable() else {
            notificationResult = "请先在通知设置中启用并配置渠道"
            return
        }
        sendNotification(report()) { [weak self] error in
            self?.notificationResult = error.map { "安全报告发送失败：\($0)" } ?? "安全报告已提交通知渠道"
        }
    }

    func apply(_ scan: SecurityScan) {
        isScanning = false
        if let current = scan.protections {
            let previousProtections = protections.isEmpty ? knownProtections : protections
            protections = current
            protectionCheckedAt = scan.date
            for check in ProtectionCheck.allCases {
                let next = current[check.rawValue] ?? .unknown
                let previous = previousProtections[check.rawValue]
                if let previous, previous != next {
                    record(.protectionChanged, "\(check.title)：\(previous.title) → \(next.title)", notify: true)
                }
                // Keep the last confirmed status across temporary query failures.
                if next != .unknown { knownProtections[check.rawValue] = next }
            }
            if let data = try? JSONEncoder().encode(knownProtections) { defaults.set(data, forKey: Keys.protections) }
        }
        remoteSessions = scan.sessions
        listeners = scan.listeners
        networkCheckedAt = scan.date
        if let current = scan.sessions.map(Set.init) {
            if let previous = knownSessions {
                for session in current.subtracting(previous).sorted(by: { $0.id < $1.id }) {
                    record(.remoteSessionObserved, "新观察到远程终端会话：\(session.summary)" + awaySuffix, notify: true)
                }
            }
            knownSessions = current
        }
        if let current = scan.listeners.map(Set.init) {
            if let previous = knownListeners {
                let added = current.subtracting(previous).sorted { $0.id < $1.id }
                if !added.isEmpty {
                    record(.networkExposureChanged, "新增非回环 TCP 监听：" + added.prefix(12).map(\.summary).joined(separator: "、"), notify: true)
                }
            }
            knownListeners = current
        }
        if scan.authenticationQueried { applyAuthentication(scan.authentication, at: scan.date) }
        if scan.localAuthenticationQueried { applyLocalAuthentication(scan.localAuthentication, at: scan.date) }
        if let sample = scan.connectionSample {
            let ended = sshConnections.apply(events: scan.authentication?.events ?? authenticationEvents, sample: sample,
                                              authenticatedRead: scan.authentication != nil)
            for record in ended {
                activity.record(.sshConnectionEnded, source: .system, detail: record.summary, at: sample.date)
                enqueueAlert(record.summary, kind: .sshConnectionEnded, at: sample.date)
            }
            for connection in longSSHReminders.observe(sshConnections.records, at: sample.date) {
                let text = "已达到长连接阈值 \(longSSHReminders.hours) 小时\n" + connection.summary
                activity.record(.sshLongConnection, source: .system, detail: text, at: sample.date)
                enqueueAlert(text, kind: .sshLongConnection, at: sample.date)
            }
            persistLongSSHReminders()
            if let data = try? JSONEncoder().encode(sshConnections) { defaults.set(data, forKey: Keys.sshConnections) }
        }
        if let observations = scan.settings {
            settingsCheckedAt = scan.date
            settingObservations = observations
            for observation in observations {
                if let change = settingsBaseline.apply(observation) {
                    let compliance = expectations.comparison(observation)
                    record(change.kind, change.text + "（\(compliance.title)）", notify: true)
                }
            }
            if let data = try? JSONEncoder().encode(settingsBaseline) { defaults.set(data, forKey: "screenGuard.security.settingsBaseline.v1") }
        }
        if let observations = scan.configuration {
            configurationCheckedAt = scan.date
            configurationObservations = observations
            // A signature belongs to this exact plist version, not just a reused path.
            startupSignatures.removeAll()
            for observation in observations {
                for change in configurationBaseline.apply(observation) {
                    record(change.kind, change.text, notify: true)
                }
            }
            if let data = try? JSONEncoder().encode(configurationBaseline) { defaults.set(data, forKey: Keys.configuration) }
        }
    }

    var startupItems: [ConfigurationEntry] {
        configurationObservations.filter { $0.area == .startup }.flatMap { Array(($0.entries ?? [:]).values) }
            .sorted { $0.id < $1.id }
    }

    var configurationSummary: String {
        var lines = ["关键配置与自启动检查：" + (configurationCheckedAt.map { NotificationText.timestamp($0) } ?? "尚未检查")]
        lines += configurationObservations.map { observation in
            "\(observation.title)：" + (observation.entries.map { "可读 · \($0.count) 项" } ?? "未知 · 读取失败或采样不完整")
        }
        lines.append("当前用户授权密钥、标准 SSH 配置/片段、管理员/SSH 允许组，以及用户和 /Library 下的 LaunchAgents/LaunchDaemons；自定义 Include、其他用户、嵌套组、现代登录项和实际任务运行状态未覆盖。")
        return lines.joined(separator: "\n")
    }

    func saveTrustedSSHAddresses(_ text: String) -> String? {
        guard text.utf8.count <= 8_192 else { return "来源列表过长，最多 128 个 IP" }
        let values = text.split { $0.isWhitespace || $0 == "," || $0 == "，" }.map(String.init)
        guard values.count <= 128 else { return "最多保存 128 个 IP" }
        let canonical = values.compactMap(IPAddress.canonical)
        guard canonical.count == values.count else { return "请输入完整 IPv4/IPv6 地址，不支持域名、网段或通配符" }
        let next = Array(Set(canonical)).sorted()
        guard next != trustedSSHAddresses else { return nil }
        trustedSSHAddresses = next
        defaults.set(next, forKey: Keys.trustedSSHAddresses)
        activity.record(.configurationChanged, source: .menu, detail: "SSH 可信来源已更新，共 \(next.count) 个；连续失败和失败后成功提醒继续生效")
        return nil
    }

    func checkSignature(_ entry: ConfigurationEntry) {
        guard let program = entry.program, startupSignatures[entry.id] != "检查中…" else { return }
        startupSignatures[entry.id] = "检查中…"
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = SecurityConfigurationReader.signature(for: program)
            Task { @MainActor [weak self] in
                guard let self, self.startupItems.contains(where: { $0 == entry }) else { return }
                self.startupSignatures[entry.id] = result
            }
        }
    }

    var authenticationSummary: String {
        let recent = authenticationEvents.filter { $0.date >= Date().addingTimeInterval(-86_400) }
        let failed = recent.filter { $0.outcome == .failed }.count
        let accepted = recent.filter { $0.outcome == .accepted }.count
        let invalid = recent.filter { $0.outcome == .invalidUser || $0.outcome == .attemptsExceeded }.count
        var lines = ["SSH 认证日志：\(authenticationStatus)",
                     "最近 24 小时可见记录（最多 500 条）：失败 \(failed)，成功 \(accepted)，无效账号/超限 \(invalid)"]
        if let date = authenticationCheckedAt {
            lines.append("最近查询：\(date.formatted(date: .abbreviated, time: .standard))")
        }
        lines += recent.filter { $0.outcome != .accepted }.prefix(3).map {
            "\($0.date.formatted(date: .abbreviated, time: .standard)) \($0.summary)"
        }
        let risks = activity.events.filter { $0.kind == .sshRiskDetected && $0.date >= Date().addingTimeInterval(-86_400) }.prefix(3)
        if !risks.isEmpty {
            lines.append("最近风险判定：")
            lines += risks.map { "\(NotificationText.timestamp($0.date)) \(NotificationText.singleLine($0.detail ?? "", limit: 400))" }
        }
        lines.append("只统计系统可见 SSH 日志，零条不等于没有尝试；本机界面失败另见“界面登录”。")
        lines.append("风险规则：同一 IP 5 分钟内 ≥5 条失败/拒绝；同 IP、同账号 10 分钟内 ≥3 条失败后成功；成功来源首次出现。可信 IP \(trustedSSHAddresses.count) 个，仅减少常规成功与新来源提醒。")
        return lines.joined(separator: "\n")
    }

    var localAuthenticationSummary: String {
        let recent = localAuthenticationEvents.filter { $0.date >= Date().addingTimeInterval(-86_400) }
        let time = localAuthenticationCheckedAt.map { NotificationText.timestamp($0) } ?? "尚未检查"
        var lines = ["本机登录/锁屏界面：\(localAuthenticationStatus)", "最近查询：\(time)",
                     "最近 24 小时已采集失败日志：\(recent.count) 条（最多 500 条，不等于输错次数）"]
        lines += recent.prefix(5).map { "\(NotificationText.timestamp($0.date)) \($0.failure.title)" }
        lines.append("尽力监测：约 30 秒查询，仅识别登录窗口的明确密码错误、指纹不匹配和认证拒绝；取消验证和系统故障不计入。初次或中断后最多回看 1 小时。")
        lines.append("未发现日志不等于没有失败；普通认证拒绝无法确认是否输错密码。账号、FileVault 启动前验证及未公开事件不在可确认范围。无需额外辅助功能权限。")
        return lines.joined(separator: "\n")
    }

    var sshConnectionSummary: String { sshConnections.report() }

    private func applyLocalAuthentication(_ read: LocalAuthenticationRead?, at date: Date) {
        localAuthenticationCheckedAt = read?.readAt ?? date
        guard let read else {
            if localAuthenticationReadable == true {
                record(.securityCoverageGap, "本机界面认证日志读取失败；登录/锁屏验证失败状态未知", notify: true)
            }
            localAuthenticationReadable = false
            localAuthenticationStatus = "未知 · 日志查询失败、超时或权限不足"
            return
        }
        localAuthenticationReadable = true
        let cutoff = read.readAt.addingTimeInterval(-86_400)
        localHistory.seen = localHistory.seen.filter { $0.value >= cutoff }
        for event in read.events where localHistory.seen[event.id] == nil {
            localHistory.seen[event.id] = event.date
            localHistory.events.append(event)
            let historical = event.date < startedAt.addingTimeInterval(-5)
            activity.record(.localAuthenticationFailed, source: .system,
                            detail: event.summary + (historical ? "（历史补录）" : ""), at: event.date)
            enqueueAlert(event.summary, kind: .localAuthenticationFailed, historical: historical, at: event.date)
        }
        localHistory.events = Array(localHistory.events.filter { $0.date >= cutoff }.sorted { $0.date > $1.date }.prefix(500))
        localHistory.seen = Dictionary(uniqueKeysWithValues: localHistory.seen.sorted { $0.value > $1.value }
            .prefix(10_000).map { ($0.key, $0.value) })
        localHistory.cursor = read.readAt
        localAuthenticationEvents = localHistory.events
        localAuthenticationStatus = localHistory.events.isEmpty
            ? "日志可读 · 尚未采集到可识别的失败事件"
            : "已采集明确失败事件 · 日志覆盖有限"
        if let data = try? JSONEncoder().encode(localHistory) { defaults.set(data, forKey: Keys.localAuthentication) }
    }

    private func applyAuthentication(_ read: SSHAuthenticationRead?, at date: Date) {
        authenticationCheckedAt = date
        guard let read else {
            if authenticationReadable == true {
                record(.securityCoverageGap, "SSH 认证日志读取失败：可能为权限不足、超时或输出不完整；后续登录尝试状态未知", notify: true)
            }
            authenticationReadable = false
            authenticationStatus = "未知 · 查询失败、权限不足或输出不完整"
            return
        }
        authenticationReadable = true
        authenticationStatus = "可读 · 仅覆盖系统可见记录"
        let cutoff = read.readAt.addingTimeInterval(-86_400)
        authenticationSeen = authenticationSeen.filter { $0.value >= cutoff }
        for event in read.events.sorted(by: { $0.date < $1.date }) where authenticationSeen[event.id] == nil {
            authenticationSeen[event.id] = event.date
            authenticationEvents.append(event)
            let kind: ActivityKind
            switch event.outcome {
            case .failed: kind = .sshAuthenticationFailed
            case .accepted: kind = .sshAuthenticationAccepted
            case .invalidUser: kind = .sshInvalidUser
            case .attemptsExceeded: kind = .sshAttemptsExceeded
            }
            let historical = event.date < startedAt.addingTimeInterval(-5)
            activity.record(kind, source: .system, detail: event.summary + (historical ? "（历史补录）" : ""), at: event.date)
            let findings = sshRisk.observe(event, trusted: Set(trustedSSHAddresses), historical: historical)
            for finding in findings {
                let text = finding.text + (historical ? "（历史补录）" : "")
                activity.record(.sshRiskDetected, source: .system, detail: text, at: finding.date)
                enqueueAlert(text, kind: .sshRiskDetected, historical: historical, at: finding.date)
            }
            // Import successful historical authentications without treating them as new logins.
            let trustedSuccess = event.outcome == .accepted && IPAddress.canonical(event.address).map { trustedSSHAddresses.contains($0) } == true
            if findings.isEmpty, !trustedSuccess, !historical || event.outcome != .accepted {
                enqueueAlert(event.summary, kind: kind, authentication: event, historical: historical, at: event.date)
            }
        }
        sshRisk.finishRead(at: read.readAt)
        if let data = try? JSONEncoder().encode(sshRisk) { defaults.set(data, forKey: Keys.sshRisk) }
        authenticationEvents = Array(authenticationEvents.filter { $0.date >= cutoff }.sorted { $0.date > $1.date }.prefix(500))
        // Keep enough identities for the full 24-hour query overlap. On heavy activity, retain the latest 10,000.
        authenticationSeen = Dictionary(uniqueKeysWithValues: authenticationSeen.sorted { $0.value > $1.value }.prefix(10_000).map { ($0.key, $0.value) })
        authenticationCursor = read.readAt
        defaults.set(read.readAt, forKey: Keys.authenticationCursor)
        if let data = try? JSONEncoder().encode(authenticationSeen) { defaults.set(data, forKey: Keys.authenticationSeen) }
        if let data = try? JSONEncoder().encode(authenticationEvents) { defaults.set(data, forKey: Keys.authenticationEvents) }
    }

    private var awaySuffix: String { away.active ? "（离开布防期间）" : "" }

    private func observeVolume(_ url: URL) {
        // Local external volumes can include disk images. A mount is not proof of a physical USB insertion.
        guard let values = try? url.resourceValues(forKeys: [.volumeIsInternalKey, .volumeLocalizedNameKey, .volumeIsLocalKey]),
              values.volumeIsInternal == false, values.volumeIsLocal == true else { return }
        let name = String((values.volumeLocalizedName ?? url.lastPathComponent)
            .replacingOccurrences(of: "\n", with: " ").prefix(100))
        record(.externalVolumeMounted, "外部卷已挂载：\(name)（可能为外置存储或磁盘映像）" + awaySuffix, notify: away.active)
    }

    private func record(_ kind: ActivityKind, _ text: String, notify: Bool) {
        activity.record(kind, source: .system, detail: text)
        if notify { enqueueAlert(text, kind: kind) }
    }

    private func enqueueAlert(_ text: String, kind: ActivityKind? = nil,
                              authentication: SSHAuthenticationEvent? = nil,
                              historical: Bool? = nil, at date: Date = Date(),
                              category: NotificationCategory? = nil, scene: NotificationScene? = nil) {
        let chosenCategory = category ?? .security(kind, authentication: authentication)
        let chosenScene = scene ?? notificationScene(at: date)
        guard alertsEnabled, notificationPolicy.preferences.allows(chosenCategory, in: chosenScene) else { return }
        let now = Date()
        // Repeated screen events or unstable services do not flood DingTalk.
        if authentication == nil, let previous = lastAlertAt[text], now.timeIntervalSince(previous) < 60 { return }
        lastAlertAt = lastAlertAt.filter { now.timeIntervalSince($0.value) < 60 }
        lastAlertAt[text] = now
        pendingAlerts.append(PendingSecurityAlert(id: UUID(), date: date, text: text, kind: kind,
                                                 authentication: authentication, historical: historical, scene: chosenScene, category: chosenCategory))
        // Keep higher-value findings ahead of routine auth traffic, including after a restart.
        let pinned = Set(deliveryBatchIDs)
        pendingAlerts = Array(pendingAlerts.enumerated().sorted {
            if pinned.contains($0.element.id) != pinned.contains($1.element.id) { return pinned.contains($0.element.id) }
            return $0.element.priority == $1.element.priority ? $0.offset < $1.offset : $0.element.priority > $1.element.priority
        }.prefix(50).map(\.element))
        persistAlerts()
        queueDelivery()
    }

    private func persistAlerts() {
        let ids = Set(pendingAlerts.map(\.id))
        if !deliveryBatchIDs.allSatisfy(ids.contains) { deliveryBatchIDs = [] }
        defaults.set(deliveryBatchIDs.map(\.uuidString), forKey: "screenGuard.security.deliveryBatchIDs")
        pendingCount = pendingAlerts.count
        if let data = try? JSONEncoder().encode(pendingAlerts) { defaults.set(data, forKey: Keys.pendingAlerts) }
    }

    private func queueDelivery() {
        guard notificationWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.notificationWork = nil
            self?.flushAlerts()
        }
        notificationWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    func flushAlerts(now: Date = Date()) {
        pruneAlerts()
        guard alertsEnabled, !sending, now >= retryAfter, !pendingAlerts.isEmpty,
              notificationAvailable() else { return }
        let batch = deliveryBatchIDs.isEmpty ? Array(pendingAlerts.prefix(8)) : deliveryBatchIDs.compactMap { id in pendingAlerts.first { $0.id == id } }
        deliveryBatchIDs = batch.map(\.id)
        persistAlerts()
        let ids = Set(batch.map(\.id))
        let message = SecurityNotificationFormatter.message(batch)
        sending = true
        sendNotification(message) { [weak self] error in
            guard let self else { return }
            self.sending = false
            if let error {
                self.retryAfter = Date().addingTimeInterval(300)
                self.notificationResult = "安全通知发送失败，5 分钟后重试：\(error)"
            } else {
                self.deliveryBatchIDs = []
                self.pendingAlerts.removeAll { ids.contains($0.id) }
                self.persistAlerts()
                self.notificationResult = "安全通知已提交通知渠道"
                self.queueDelivery()
            }
        }
    }
}
