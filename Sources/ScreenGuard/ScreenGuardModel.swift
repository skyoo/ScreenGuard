import AppKit
import Combine
import Foundation

@MainActor
final class ScreenGuardModel: ObservableObject {
    enum IdleAction: Int, CaseIterable {
        case displaySleep
        case lock
        case lockAndSleep

        var title: String {
            switch self {
            case .displaySleep: return "仅熄屏"
            case .lock: return "仅锁屏"
            case .lockAndSleep: return "锁屏并熄屏"
            }
        }
    }

    @Published private(set) var isMonitoring: Bool
    @Published private(set) var pauseUntil: Date?
    private let pauseController: MonitoringPauseController
    @Published var autoLock: Bool {
        didSet {
            defaults.set(autoLock, forKey: Keys.autoLock)
            if autoLock != oldValue { recordPolicyChange("自动锁屏策略") }
        }
    }
    @Published var lockAndSleep: Bool {
        didSet {
            defaults.set(lockAndSleep, forKey: Keys.lockAndSleep)
            if lockAndSleep != oldValue { recordPolicyChange("锁屏后熄屏策略") }
        }
    }
    @Published var idleMinutes: Int {
        didSet {
            let clamped = min(max(idleMinutes, 1), 120)
            if clamped != idleMinutes {
                idleMinutes = clamped
                return
            }
            defaults.set(idleMinutes, forKey: Keys.idleMinutes)
            if idleMinutes != oldValue { recordPolicyChange("空闲阈值：\(idleMinutes) 分钟") }
        }
    }
    @Published private(set) var idleSeconds: Double = 0
    @Published private(set) var idleReadingAvailable = false
    @Published var lockedDisplaySleepMinutes: Int {
        didSet {
            let clamped = min(30, max(1, lockedDisplaySleepMinutes))
            if clamped != lockedDisplaySleepMinutes { lockedDisplaySleepMinutes = clamped; return }
            defaults.set(lockedDisplaySleepMinutes, forKey: Keys.lockedDisplaySleepMinutes)
            if lockedDisplaySleepMinutes != oldValue { recordPolicyChange("锁屏后 \(lockedDisplaySleepMinutes) 分钟自动熄屏") }
        }
    }
    private var lockedDisplaySleepPolicy = LockedDisplaySleepPolicy()
    @Published var respectDisplaySleepRequests: Bool {
        didSet {
            defaults.set(respectDisplaySleepRequests, forKey: Keys.respectDisplaySleepRequests)
            guard respectDisplaySleepRequests != oldValue else { return }
            displaySleepGuard.reset(); displaySleepGeneration = UUID()
            displaySleepProtection = respectDisplaySleepRequests ? .unknown : .disabled
            idleWasReset = true; lastIdleActionAt = nil
            recordPolicyChange(respectDisplaySleepRequests ? "保持亮屏保护已开启" : "保持亮屏保护已关闭")
        }
    }
    @Published private(set) var displaySleepProtection: IdleDisplaySleepGuard.State = .unknown
    let displaySleepRules = DisplaySleepProtectionRules()
    private var displaySleepGuard = IdleDisplaySleepGuard()
    private var displaySleepGeneration = UUID()
    private var displaySleepReadInProgress = false
    private var displaySleepSnapshot = DisplaySleepRequestSnapshot(date: .distantPast, processIDs: nil)
    @Published private(set) var systemState = SystemStateReader.read()
    @Published private(set) var lastAction: String = "等待操作"
    @Published private(set) var lastError: String?
    @Published private(set) var accessibilityGranted = false
    @Published var dingTalkEnabled = false
    @Published var dingTalkClientID = ""
    @Published var dingTalkSecretInput = ""
    @Published var dingTalkStaffIDs = ""
    @Published var dingTalkReadOnly = false
    @Published private(set) var dingTalkStatus = "未配置"
    @Published private(set) var dingTalkSecretAvailable = false
    @Published private(set) var dingTalkConnectionState: DingTalkConnectionState = .disabled
    @Published private(set) var dingTalkLastConnectedAt: Date?
    @Published private(set) var dingTalkLastReceivedAt: Date?
    @Published private(set) var dingTalkLastRepliedAt: Date?
    @Published private(set) var dingTalkLastError: String?
    @Published private(set) var dingTalkReceivedCount = 0
    @Published private(set) var dingTalkRepliedCount = 0
    @Published private(set) var dingTalkLastNotificationAt: Date?

    private let defaults = UserDefaults.standard
    private var timer: Timer?
    private var commandServer: LocalCommandServer?
    private var dingTalkProcess: Process?
    private var dingTalkRetry: DispatchWorkItem?
    private var dingTalkRetryAttempt = 0
    private var dingTalkStartedAt: Date?
    private var dingTalkReady = false
    private var helperOutage = false
    private var outageNotificationPending = false
    private var recoveryNotificationPending = false
    private var outageEpoch = 0
    private var dingTalkClientSecret: String?
    private var lastIdleActionAt: Date?
    private var idleWasReset = true
    private let usage = UsageStore.shared
    let appUsage = AppUsageStore.shared
    private let activity = ActivityLogStore.shared
    let security = SystemSecurityMonitor.shared
    private var configurationSource: ActivitySource = .menu
    private let reportScheduler = ReportScheduler.shared
    private var workspaceObservers: [NSObjectProtocol] = []
    private var sessionIsActive = true
    private var hasObservedSystemState = false
    private var screenStatusChanges = ScreenStatusChangeTracker()
    private var pendingStatusNotification: DispatchWorkItem?

    private enum Keys {
        static let isMonitoring = "screenGuard.monitoring"
        static let autoLock = "screenGuard.autoLock"
        static let lockAndSleep = "screenGuard.lockAndSleep"
        static let idleMinutes = "screenGuard.idleMinutes"
        static let respectDisplaySleepRequests = "screenGuard.respectDisplaySleepRequests"
        static let lockedDisplaySleepMinutes = "screenGuard.lockedDisplaySleepMinutes"
        static let stateNotifications = "screenGuard.notification.stateChanges"
        static let dingTalkLastConnectedAt = "screenGuard.dingtalk.health.lastConnectedAt"
        static let dingTalkLastReceivedAt = "screenGuard.dingtalk.health.lastReceivedAt"
        static let dingTalkLastRepliedAt = "screenGuard.dingtalk.health.lastRepliedAt"
        static let dingTalkLastError = "screenGuard.dingtalk.health.lastError"
        static let dingTalkReceivedCount = "screenGuard.dingtalk.health.receivedCount"
        static let dingTalkRepliedCount = "screenGuard.dingtalk.health.repliedCount"
        static let dingTalkLastNotificationAt = "screenGuard.dingtalk.health.lastNotificationAt"
    }

    init() {
        pauseController = MonitoringPauseController()
        isMonitoring = pauseController.enabled
        pauseUntil = pauseController.resumeAt
        autoLock = defaults.object(forKey: Keys.autoLock) as? Bool ?? false
        lockAndSleep = defaults.object(forKey: Keys.lockAndSleep) as? Bool ?? true
        idleMinutes = defaults.object(forKey: Keys.idleMinutes) as? Int ?? 5
        lockedDisplaySleepMinutes = min(30, max(1, defaults.object(forKey: Keys.lockedDisplaySleepMinutes) as? Int ?? 1))
        respectDisplaySleepRequests = defaults.object(forKey: Keys.respectDisplaySleepRequests) as? Bool ?? true
        displaySleepProtection = respectDisplaySleepRequests ? .unknown : .disabled
        accessibilityGranted = LockService.isAccessibilityGranted
        if let config = DingTalkConfigStore.load() {
            dingTalkEnabled = config.enabled
            dingTalkClientID = config.clientID
            dingTalkStaffIDs = config.allowedStaffIDs.joined(separator: "\n")
            dingTalkReadOnly = config.readOnly
        }
        dingTalkClientSecret = ScreenGuardKeychain.read(account: "client-secret")
        dingTalkSecretAvailable = dingTalkClientSecret != nil
        loadDingTalkHealth()
        dingTalkConnectionState = dingTalkEnabled ? .connecting : .disabled
        dingTalkStatus = dingTalkClientID.isEmpty
            ? "未配置"
            : (dingTalkSecretAvailable ? "凭据已保存" : "缺少 Client Secret")
        commandServer = LocalCommandServer { [weak self] command in
            guard let self else { return "ERR app unavailable" }
            let semaphore = DispatchSemaphore(value: 0)
            var response = "ERR app unavailable"
            Task { @MainActor [weak self] in
                response = self?.handleLocalCommand(command) ?? "ERR app unavailable"
                semaphore.signal()
            }
            semaphore.wait()
            return response
        }
        commandServer?.start()
        pauseController.onChange = { [weak self] change in
            guard let self else { return }
            self.isMonitoring = change.enabled; self.pauseUntil = change.resumeAt
            self.idleWasReset = true; self.lastIdleActionAt = nil
            self.displaySleepGeneration = UUID()
            self.lockedDisplaySleepPolicy.reset()
            self.activity.record(change.enabled ? .monitoringResumed : .monitoringPaused, source: change.source, detail: change.detail)
            self.record(change.detail)
            if OutboundNotification.available {
                OutboundNotification.send(.status("\(change.enabled ? "▶️" : "⏸") \(change.detail)\n状态时间：\(NotificationText.timestamp(Date()))")) { [weak self] error in
                    if let error { self?.recordError("通知失败：\(error)") }
                }
            }
        }
        pauseController.checkExpiry(idleMinutes: idleMinutes)
        displaySleepRules.onChange = { [weak self] in
            guard let self else { return }
            self.displaySleepGeneration = UUID()
            self.idleWasReset = true; self.lastIdleActionAt = nil
            self.recordPolicyChange("保持亮屏应用规则已更新")
        }
        installWorkspaceObservers()
        activity.record(.appStarted, source: .app)
        security.start()
        DeviceStateMonitor.shared.start()
        RemoteControlRuntime.shared.start()
        startDingTalkIfConfigured()
        refreshUsageSample()
        startTimer()
        OutboundNotification.send(.launch) { error in
            if let error { NSLog("ScreenGuard launch notification failed: %@", error) }
        }
    }

    deinit {
        timer?.invalidate()
        pendingStatusNotification?.cancel()
        dingTalkRetry?.cancel()
        dingTalkProcess?.terminate()
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    var statusSymbol: String {
        if !isMonitoring { return "pause.circle" }
        if autoLock { return "lock.shield" }
        return "moon.zzz"
    }

    var idleDescription: String {
        guard idleReadingAvailable else { return "未知" }
        let total = Int(idleSeconds)
        let minutes = total / 60
        let seconds = total % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    var idleAction: IdleAction {
        get {
            guard autoLock else { return .displaySleep }
            return lockAndSleep ? .lockAndSleep : .lock
        }
        set {
            autoLock = newValue != .displaySleep
            lockAndSleep = newValue == .lockAndSleep
        }
    }

    func refreshAccessibilityPermission() {
        let granted = LockService.isAccessibilityGranted
        if accessibilityGranted != granted {
            activity.record(.configurationChanged, source: .system,
                            detail: granted ? "辅助功能权限已授予" : "辅助功能权限已撤销")
        }
        accessibilityGranted = granted
    }

    private func recordPolicyChange(_ description: String) {
        activity.record(.configurationChanged, source: configurationSource, detail: description)
    }

    func refreshSystemState() {
        let previous = systemState
        systemState = SystemStateReader.read()
        screenStatusChanges.observe(systemState, sessionActive: sessionIsActive)
        activity.observe(systemState)
        security.observe(systemState)
        if !hasObservedSystemState {
            hasObservedSystemState = true
        } else if (systemState.display != .unknown && systemState.display != previous.display) ||
                    (systemState.lock != .unknown && systemState.lock != previous.lock) {
            queueStatusNotification()
        }
    }

    func setMonitoring(_ enabled: Bool, source: ActivitySource = .menu) {
        pauseController.setEnabled(enabled, idleMinutes: idleMinutes, source: source)
    }

    @discardableResult
    func pause(_ request: TimedPauseRequest, source: ActivitySource = .menu) -> Bool {
        let now = Date()
        guard let deadline = request.deadline(now: now) else { return false }
        return pauseController.pause(until: deadline, now: now, source: source)
    }

    var pauseDescription: String {
        guard let pauseUntil else { return "无限期暂停" }
        let minutes = max(0, Int(ceil(pauseUntil.timeIntervalSinceNow / 60)))
        return "\(pauseUntil.formatted(date: .abbreviated, time: .shortened)) 恢复 · 约 \(minutes) 分钟后"
    }

    func screenSleepNow(source: ActivitySource = .menu, detail: String? = nil) {
        do {
            try PowerService.displaySleepNow()
            usage.recordDisplaySleep()
            activity.record(.sleepRequested, source: source, detail: detail ?? actionDetail(for: source))
            record("已执行立即熄屏")
        } catch {
            activity.record(.actionFailed, source: source, detail: error.localizedDescription)
            recordError("熄屏失败：\(error.localizedDescription)")
        }
    }

    func lockNow(source: ActivitySource = .menu) {
        _ = performLock(source: source)
    }

    func lockAndSleepNow(source: ActivitySource = .menu) {
        guard performLock(source: source) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.screenSleepNow(source: source)
        }
    }

    private func performLock(source: ActivitySource) -> Bool {
        refreshAccessibilityPermission()
        guard accessibilityGranted else {
            activity.record(.actionFailed, source: source, detail: "缺少辅助功能权限")
            recordError("锁屏需要辅助功能权限，请在系统设置中允许 ScreenGuard")
            LockService.openAccessibilitySettings()
            return false
        }

        do {
            try LockService.lockScreen()
            usage.recordLock()
            activity.record(.lockRequested, source: source, detail: actionDetail(for: source))
            record("已执行立即锁屏")
            return true
        } catch {
            activity.record(.actionFailed, source: source, detail: error.localizedDescription)
            recordError("锁屏失败：\(error.localizedDescription)")
            return false
        }
    }

    func requestAccessibilityPermission() {
        LockService.openAccessibilitySettings()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.refreshAccessibilityPermission()
        }
    }

    func clearError() {
        lastError = nil
    }

    func reconnectDingTalk() {
        guard dingTalkEnabled else {
            dingTalkConnectionState = .disabled
            dingTalkStatus = "已停用"
            return
        }
        dingTalkLastError = nil
        startDingTalkIfConfigured()
    }

    var dingTalkSecretSaved: Bool {
        dingTalkSecretAvailable
    }

    func setDingTalkEnabled(_ enabled: Bool) {
        dingTalkEnabled = enabled
        saveDingTalkConfiguration()
    }

    func saveDingTalkConfiguration() {
        let previous = DingTalkConfigStore.load()
        let clientID = dingTalkClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let staffIDs = Array(Set(dingTalkStaffIDs
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，;；")))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty })).sorted()
        guard !dingTalkEnabled || (!clientID.isEmpty && !staffIDs.isEmpty) else {
            dingTalkStatus = "启用前请填写 Client ID 和白名单 Staff ID"
            stopDingTalk()
            return
        }

        do {
            var changed: [String] = []
            if !dingTalkSecretInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let secret = dingTalkSecretInput.trimmingCharacters(in: .whitespacesAndNewlines)
                try ScreenGuardKeychain.write(secret, account: "client-secret")
                dingTalkClientSecret = secret
                dingTalkSecretAvailable = true
                dingTalkSecretInput = ""
                changed.append("机器人密钥")
            }
            let config = DingTalkConfigFile(enabled: dingTalkEnabled, clientID: clientID,
                                           allowedStaffIDs: staffIDs, readOnly: dingTalkReadOnly)
            try DingTalkConfigStore.save(config)
            if previous?.enabled != dingTalkEnabled { changed.append("远程控制开关") }
            if previous?.clientID != clientID { changed.append("机器人身份") }
            if Set(previous?.allowedStaffIDs ?? []) != Set(staffIDs) { changed.append("账号白名单") }
            if (previous?.readOnly ?? false) != dingTalkReadOnly { changed.append("只读模式") }
            if !changed.isEmpty {
                activity.record(.configurationChanged, source: .menu,
                                detail: "已修改：" + changed.joined(separator: "、"))
            }
            dingTalkClientID = clientID
            dingTalkStaffIDs = staffIDs.joined(separator: "\n")
            if dingTalkEnabled {
                startDingTalkIfConfigured()
            } else {
                stopDingTalk()
                dingTalkConnectionState = .disabled
                dingTalkStatus = "已停用"
            }
        } catch {
            dingTalkStatus = "保存失败：\(error.localizedDescription)"
        }
    }

    func sendTestNotification() {
        saveDingTalkConfiguration()
        guard dingTalkEnabled, dingTalkSecretAvailable else { return }
        DingTalkNotification.send(.test) { error in
            if let error { NSLog("ScreenGuard test notification failed: %@", error) }
        }
    }

    func sendCurrentStatusNotification() {
        saveDingTalkConfiguration()
        guard dingTalkEnabled, dingTalkSecretAvailable else { return }
        refreshSystemState()
        pendingStatusNotification?.cancel()
        pendingStatusNotification = nil
        guard let message = screenStatusChanges.message(policy: monitoringSummary, current: true) else { return }
        DingTalkNotification.send(.status(message)) { [weak self] error in
            if let error { self?.dingTalkStatus = "状态通知失败：\(error)" }
        }
    }

    private func startDingTalkIfConfigured(isRetry: Bool = false) {
        stopDingTalk(resetRetry: !isRetry)
        guard dingTalkEnabled else {
            dingTalkConnectionState = .disabled
            dingTalkStatus = "已停用"
            return
        }
        dingTalkConnectionState = isRetry ? .reconnecting : .connecting
        guard dingTalkEnabled,
              !dingTalkClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !dingTalkStaffIDs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let clientSecret = dingTalkClientSecret,
              !clientSecret.isEmpty else {
            if dingTalkEnabled {
                dingTalkConnectionState = .notConfigured
                dingTalkStatus = "缺少钉钉配置或 Client Secret"
            }
            return
        }
        guard let executableURL = DingTalkExecutable.url else {
            dingTalkConnectionState = .disconnected
            dingTalkStatus = "未找到钉钉辅助进程"
            return
        }

        let process = Process()
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        let diagnostics = ProcessDiagnostics()
        let outputParser = DingTalkHelperOutputParser()
        process.executableURL = executableURL
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        outputPipe.fileHandleForReading.readabilityHandler = { [weak self, weak process] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            for line in outputParser.append(data) {
                guard let event = DingTalkHelperEvent.parse(line) else { continue }
                Task { @MainActor in
                    guard let self, let process else { return }
                    self.handleDingTalkHelperEvent(event, process: process)
                }
            }
        }
        errorPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                diagnostics.append(data)
            }
        }
        process.terminationHandler = { [weak self, weak process, outputPipe, errorPipe] _ in
            outputPipe.fileHandleForReading.readabilityHandler = nil
            errorPipe.fileHandleForReading.readabilityHandler = nil
            if let remaining = try? errorPipe.fileHandleForReading.readToEnd(),
               !remaining.isEmpty {
                diagnostics.append(remaining)
            }
            Task { @MainActor in
                guard let self,
                      let process,
                      self.dingTalkProcess === process else { return }
                self.dingTalkProcess = nil
                if self.dingTalkReady, let startedAt = self.dingTalkStartedAt,
                   Date().timeIntervalSince(startedAt) >= 60 {
                    self.dingTalkRetryAttempt = 0
                }
                self.dingTalkStartedAt = nil
                self.scheduleDingTalkRestart(reason: diagnostics.lastLine ?? "辅助进程已退出")
            }
        }
        do {
            try process.run()
            try? outputPipe.fileHandleForWriting.close()
            try? errorPipe.fileHandleForWriting.close()
            inputPipe.fileHandleForWriting.write(Data("\(clientSecret)\n".utf8))
            try? inputPipe.fileHandleForWriting.close()
            dingTalkProcess = process
            dingTalkStartedAt = Date()
            dingTalkReady = false
            dingTalkConnectionState = isRetry ? .reconnecting : .connecting
            dingTalkStatus = "正在连接钉钉"
        } catch {
            outputPipe.fileHandleForReading.readabilityHandler = nil
            errorPipe.fileHandleForReading.readabilityHandler = nil
            try? outputPipe.fileHandleForWriting.close()
            try? errorPipe.fileHandleForWriting.close()
            try? inputPipe.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            scheduleDingTalkRestart(reason: "启动失败：\(error.localizedDescription)")
        }
    }

    private func stopDingTalk(resetRetry: Bool = true) {
        dingTalkRetry?.cancel()
        dingTalkRetry = nil
        if resetRetry { dingTalkRetryAttempt = 0 }
        dingTalkProcess?.terminate()
        dingTalkProcess = nil
        dingTalkStartedAt = nil
        dingTalkReady = false
        if resetRetry {
            helperOutage = false
            outageNotificationPending = false
            recoveryNotificationPending = false
            outageEpoch += 1
        }
    }

    private func scheduleDingTalkRestart(reason: String) {
        guard dingTalkEnabled, DingTalkConfigStore.load()?.enabled == true else {
            dingTalkConnectionState = .disconnected
            dingTalkLastError = reason
            persistDingTalkHealth()
            dingTalkStatus = "已断开：\(reason)"
            return
        }
        dingTalkReady = false
        dingTalkConnectionState = .reconnecting
        dingTalkLastError = reason
        persistDingTalkHealth()
        recoveryNotificationPending = false
        if !helperOutage {
            helperOutage = true
            outageEpoch += 1
            let epoch = outageEpoch
            outageNotificationPending = true
            OutboundNotification.send(.helperStopped) { [weak self] error in
                guard let self, self.outageEpoch == epoch else { return }
                self.outageNotificationPending = false
                if let error { NSLog("ScreenGuard helper outage notification failed: %@", error) }
                if self.recoveryNotificationPending { self.sendHelperRecoveredNotification() }
            }
        }
        dingTalkRetryAttempt += 1
        let delay = DingTalkRetryPolicy.delay(for: dingTalkRetryAttempt)
        dingTalkStatus = "已断开：\(reason)；\(Int(delay)) 秒后重连"
        let retry = DispatchWorkItem { [weak self] in
            self?.startDingTalkIfConfigured(isRetry: true)
        }
        dingTalkRetry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: retry)
    }

    private func dingTalkDidBecomeReady(_ process: Process) {
        guard dingTalkProcess === process, process.isRunning, !dingTalkReady else { return }
        dingTalkReady = true
        dingTalkConnectionState = .connected
        dingTalkLastConnectedAt = Date()
        dingTalkLastError = nil
        persistDingTalkHealth()
        dingTalkStatus = "已连接"
        guard helperOutage else { return }
        if outageNotificationPending {
            recoveryNotificationPending = true
        } else {
            sendHelperRecoveredNotification()
        }
    }

    private func handleDingTalkHelperEvent(_ event: DingTalkHelperEvent, process: Process) {
        guard dingTalkProcess === process else { return }
        switch event {
        case .ready:
            dingTalkDidBecomeReady(process)
        case .received:
            dingTalkLastReceivedAt = Date()
            dingTalkReceivedCount += 1
            persistDingTalkHealth()
        case .replied:
            dingTalkLastRepliedAt = Date()
            dingTalkRepliedCount += 1
            persistDingTalkHealth()
        case .replyFailed(let error):
            dingTalkLastError = error.isEmpty ? "私信回复失败" : error
            activity.record(.actionFailed, source: .dingTalk, detail: "私信回复失败")
            persistDingTalkHealth()
        case .audit(let kind, let detail, let actor):
            activity.record(kind, source: .dingTalk, detail: detail.isEmpty ? nil : detail, actor: actor)
        }
    }

    private func loadDingTalkHealth() {
        dingTalkLastConnectedAt = defaults.object(forKey: Keys.dingTalkLastConnectedAt) as? Date
        dingTalkLastReceivedAt = defaults.object(forKey: Keys.dingTalkLastReceivedAt) as? Date
        dingTalkLastRepliedAt = defaults.object(forKey: Keys.dingTalkLastRepliedAt) as? Date
        dingTalkLastError = defaults.string(forKey: Keys.dingTalkLastError)
        dingTalkReceivedCount = defaults.integer(forKey: Keys.dingTalkReceivedCount)
        dingTalkRepliedCount = defaults.integer(forKey: Keys.dingTalkRepliedCount)
        if let timestamp = defaults.object(forKey: Keys.dingTalkLastNotificationAt) as? Double {
            dingTalkLastNotificationAt = Date(timeIntervalSince1970: timestamp)
        }
    }

    private func persistDingTalkHealth() {
        setOptionalDate(dingTalkLastConnectedAt, key: Keys.dingTalkLastConnectedAt)
        setOptionalDate(dingTalkLastReceivedAt, key: Keys.dingTalkLastReceivedAt)
        setOptionalDate(dingTalkLastRepliedAt, key: Keys.dingTalkLastRepliedAt)
        if let dingTalkLastError {
            defaults.set(dingTalkLastError, forKey: Keys.dingTalkLastError)
        } else {
            defaults.removeObject(forKey: Keys.dingTalkLastError)
        }
        defaults.set(dingTalkReceivedCount, forKey: Keys.dingTalkReceivedCount)
        defaults.set(dingTalkRepliedCount, forKey: Keys.dingTalkRepliedCount)
    }

    private func setOptionalDate(_ date: Date?, key: String) {
        if let date {
            defaults.set(date, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private func sendHelperRecoveredNotification() {
        guard helperOutage, dingTalkReady, dingTalkEnabled else { return }
        helperOutage = false
        recoveryNotificationPending = false
        OutboundNotification.send(.helperRecovered) { error in
            if let error { NSLog("ScreenGuard helper recovery notification failed: %@", error) }
        }
    }

    func handleLocalCommand(_ command: String, source: ActivitySource = .app, readOnly: Bool? = nil) -> String {
        if command.hasPrefix("remote ") {
            let parts = command.split(separator: " ", maxSplits: 2)
            guard parts.count == 3, let channel = NotificationChannel(rawValue: String(parts[1])) else { return "ERR 远程来源无效" }
            if channel == .dingTalk {
                guard let config = DingTalkConfigStore.load(), config.enabled else { return "ERR 钉钉远程控制已关闭" }
                return handleLocalCommand(String(parts[2]), source: .dingTalk, readOnly: config.readOnly)
            }
            let config = RemoteControlStore.shared.configuration(channel)
            guard config.enabled else { return "ERR 此平台私信控制已关闭" }
            return handleLocalCommand(String(parts[2]), source: channel.activitySource, readOnly: config.readOnly)
        }
        if source == .dingTalk, DingTalkConfigStore.load()?.enabled != true { return "ERR 钉钉远程控制已关闭" }
        let normalized = command.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        configurationSource = source
        defer { configurationSource = .menu }
        let queries = ["status", "report daily", "report weekly", "report monthly", "audit", "审计", "security", "security events", "security logins", "security local-logins", "security connections", "guard report", "guard last", "apps daily", "apps weekly", "apps monthly", "devices"]
        if (readOnly ?? (DingTalkConfigStore.load()?.readOnly ?? false)), !queries.contains(normalized) {
            activity.record(.securityDenied, source: .app, detail: "只读模式禁止控制操作")
            return "ERR 只读模式已开启，仅允许查询"
        }
        switch normalized {
        case "devices": return DeviceStateMonitor.shared.report
        case "status":
            refreshSystemState()
            let monitorState = isMonitoring ? "监控中" : "已暂停，\(pauseDescription)"
            return "OK 显示器\(systemState.displayDescription)，\(systemState.lockDescription)；\(monitorState)，空闲后\(idleAction.title)，阈值 \(idleMinutes) 分钟，空闲 \(idleDescription)\n\(displaySleepProtection.description)\n锁屏后 \(lockedDisplaySleepMinutes) 分钟自动熄屏（暂停自动监控时不执行）"
        case "apps daily", "apps weekly", "apps monthly":
            let kind: ReportKind = normalized == "apps daily" ? .daily : (normalized == "apps weekly" ? .weekly : .monthly)
            refreshUsageSample()
            return appUsage.currentReport(kind: kind)
        case "report daily", "report weekly", "report monthly":
            let kind: ReportKind = normalized == "report daily" ? .daily
                : (normalized == "report weekly" ? .weekly : .monthly)
            refreshUsageSample()
            return UsageReportFormatter.current(kind: kind, now: Date(), usage: usage, calendar: .current, applications: appUsage)
                ?? "\(kind.title)：当前周期尚无使用记录"
        case "audit", "审计":
            return activity.auditSummary()
        case "security":
            security.scanNow()
            return security.report() + "\n\n" + activity.securitySummary(limit: 3)
        case "security events":
            return activity.securitySummary()
        case "security logins":
            security.scanNow(full: false)
            return security.authenticationSummary
        case "security local-logins":
            security.scanNow(full: false)
            return security.localAuthenticationSummary
        case "security connections":
            security.scanNow(full: false)
            return security.sshConnectionSummary
        case "guard report": return security.awayReport()
        case "guard last": return security.awayReport(previous: true)
        case "guard arm":
            refreshSystemState()
            security.arm(lock: systemState.lock, source: source)
            return "OK \(security.away.title)；解锁后仍保持布防，发送“撤防”结束。"
        case "guard disarm":
            security.disarm(source: source)
            return "OK 已撤防"
        case "sleep", "熄屏":
            screenSleepNow(source: source)
            return lastError == nil ? "OK 已熄屏" : "ERR \(lastError!)"
        case "lock", "锁屏":
            lockNow(source: source)
            return lastError == nil ? "OK 已锁屏" : "ERR \(lastError!)"
        case "lock_sleep", "锁屏并熄屏":
            lockAndSleepNow(source: source)
            return lastError == nil ? "OK 已锁屏并熄屏" : "ERR \(lastError!)"
        case "pause", "暂停":
            setMonitoring(false, source: source)
            return "OK 已暂停"
        case "resume", "恢复":
            setMonitoring(true, source: source)
            return "OK 已恢复"
        default:
            if let request = TimedPauseRequest.parse(normalized) {
                return pause(request, source: source) ? "OK 已暂停，\(pauseDescription)" : "ERR 暂停时间无效"
            }
            if normalized.hasPrefix("threshold ") || normalized.hasPrefix("阈值 ") {
                let suffix = normalized.replacingOccurrences(of: "threshold ", with: "")
                    .replacingOccurrences(of: "阈值 ", with: "")
                if let minutes = Int(suffix), (1...120).contains(minutes) {
                    idleMinutes = minutes
                    record("阈值已设为 \(minutes) 分钟")
                    return "OK 阈值已设为 \(minutes) 分钟"
                }
            }
            return "ERR 不支持的命令"
        }
    }

    private func startTimer() {
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollIdleState()
            }
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func pollIdleState() {
        pauseController.checkExpiry(idleMinutes: idleMinutes)
        refreshSystemState()
        let now = Date()
        if lockedDisplaySleepPolicy.shouldSleep(now: now, monitoring: isMonitoring, sessionActive: sessionIsActive,
            lock: systemState.lock, display: systemState.display, minutes: lockedDisplaySleepMinutes) {
            screenSleepNow(source: .automatic, detail: "锁屏状态持续亮屏达到 \(lockedDisplaySleepMinutes) 分钟")
        }
        refreshUsageSample()
        refreshDisplaySleepRequests()
        let rules = displaySleepRules.applications
        let allowed = Set(rules.map(\.bundleID))
        let sample = DisplaySleepRequestSelector.select(displaySleepSnapshot, rules: rules,
            foregroundBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, now: now) { pid in
            DisplaySleepRequestSelector.applicationBundleID(for: pid, allowed: allowed)
        }
        displaySleepProtection = displaySleepGuard.observe(sample, enabled: respectDisplaySleepRequests,
            idleMinutes: idleMinutes, now: now, sessionUnlocked: sessionIsActive && systemState.lock == .unlocked)
        // The separate lock-screen deadline also grants time to unlock after a
        // wake; an old HID idle value must not immediately extinguish it again.
        guard systemState.lock != .locked else { return }
        guard idleReadingAvailable else { return }
        guard pauseController.mayRunIdleAction() else {
            idleWasReset = true
            return
        }

        guard displaySleepProtection.allowsAutomaticAction else {
            idleWasReset = true; lastIdleActionAt = nil
            return
        }

        let threshold = Double(idleMinutes * 60)
        if idleSeconds < threshold {
            idleWasReset = true
            lastIdleActionAt = nil
            return
        }

        guard idleWasReset || shouldRetryIdleAction else { return }
        idleWasReset = false
        lastIdleActionAt = Date()

        switch idleAction {
        case .displaySleep:
            if systemState.display != .asleep { screenSleepNow(source: .automatic) }
        case .lock:
            if systemState.lock != .locked { lockNow(source: .automatic) }
        case .lockAndSleep:
            if systemState.lock == .locked {
                if systemState.display != .asleep { screenSleepNow(source: .automatic) }
            } else {
                lockAndSleepNow(source: .automatic)
            }
        }
    }

    private func refreshDisplaySleepRequests() {
        guard respectDisplaySleepRequests, systemState.lock == .unlocked, !displaySleepReadInProgress else { return }
        displaySleepReadInProgress = true
        let generation = displaySleepGeneration
        Task { @MainActor [weak self] in
            let snapshot = await Task.detached(priority: .utility) { DisplaySleepRequestReader.read() }.value
            guard let self else { return }
            self.displaySleepReadInProgress = false
            guard generation == self.displaySleepGeneration else { return }
            self.displaySleepSnapshot = snapshot
        }
    }

    private func refreshUsageSample() {
        let idle = HIDIdleReader.secondsSinceUserInput()
        idleReadingAvailable = idle != nil
        idleSeconds = idle ?? 0
        refreshSystemState()
        let screenOn = systemState.display == .awake || systemState.display == .partiallyAsleep
        let active = idleReadingAvailable && screenOn && sessionIsActive && systemState.lock == .unlocked && idleSeconds < Double(idleMinutes * 60)
        usage.sample(active: active, screenOn: screenOn)
        sampleAppUsage(active: active)
        reportScheduler.check { [weak self] error in
            self?.dingTalkStatus = error
        }
    }

    private func sampleAppUsage(active: Bool) {
        guard appUsage.enabled else { appUsage.interrupt(); return }
        let application = NSWorkspace.shared.frontmostApplication
        let identity = application?.bundleIdentifier.map { TrackedApplication(bundleID: $0, name: application?.localizedName ?? $0) }
        appUsage.sample(application: identity, active: active)
    }

    private var shouldRetryIdleAction: Bool {
        guard let lastIdleActionAt else { return true }
        return Date().timeIntervalSince(lastIdleActionAt) >= 60
    }

    private func actionDetail(for source: ActivitySource) -> String? {
        source == .automatic ? "空闲达到 \(idleMinutes) 分钟" : nil
    }

    var monitoringSummary: String {
        guard isMonitoring else { return "自动监控已暂停，\(pauseDescription)" }
        let summary = "自动监控中，空闲 \(idleMinutes) 分钟后\(idleAction.title)"
        return displaySleepProtection.allowsAutomaticAction ? summary : "\(summary)；\(displaySleepProtection.description)"
    }

    private func queueStatusNotification(after delay: TimeInterval = 2) {
        pendingStatusNotification?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingStatusNotification = nil
            self.systemState = SystemStateReader.read()
            self.screenStatusChanges.observe(self.systemState, sessionActive: self.sessionIsActive)
            self.activity.observe(self.systemState)
            self.security.observe(self.systemState)
            let remaining = self.screenStatusChanges.notificationDelay()
            if remaining > 0 {
                self.queueStatusNotification(after: remaining)
                return
            }
            let category = self.screenStatusChanges.notificationCategory
            let at = self.screenStatusChanges.eventDate
            let scene = self.security.notificationScene(at: at)
            guard let message = self.screenStatusChanges.message(policy: self.monitoringSummary) else { return }
            guard OutboundNotification.available, self.security.allowsStateNotification(category, at: at) else { return }
            OutboundNotification.send(.status(message + "\n通知场景：\(scene.title)")) { [weak self] error in
                if let error { self?.dingTalkStatus = "状态通知失败：\(error)" }
            }
        }
        pendingStatusNotification = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func installWorkspaceObservers() {
        let activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor in self?.refreshUsageSample() }
            }
        workspaceObservers.append(activation)
        let notifications: [(Notification.Name, ActivityKind)] = [
            (NSWorkspace.screensDidSleepNotification, .displaySlept),
            (NSWorkspace.screensDidWakeNotification, .displayWoke),
            (NSWorkspace.sessionDidBecomeActiveNotification, .sessionEntered),
            (NSWorkspace.sessionDidResignActiveNotification, .sessionLeft),
            (NSWorkspace.willSleepNotification, .systemSlept),
            (NSWorkspace.didWakeNotification, .systemWoke)
        ]
        for (name, kind) in notifications {
            let observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: nil
            ) { [weak self] _ in
                Task { @MainActor [weak self] in self?.handleWorkspaceEvent(kind) }
            }
            workspaceObservers.append(observer)
        }
    }

    private func handleWorkspaceEvent(_ kind: ActivityKind) {
        let now = Date()
        activity.record(kind, source: .system, at: now)
        switch kind {
        case .displaySlept:
            lockedDisplaySleepPolicy.reset()
            appUsage.interrupt()
            usage.sample(at: now, active: false, screenOn: false)
            activity.observeDisplay(.asleep, at: now)
            refreshSystemState()
            queueStatusNotification()
        case .displayWoke:
            lockedDisplaySleepPolicy.reset()
            activity.observeDisplay(.awake, at: now)
            refreshUsageSample()
            queueStatusNotification()
        case .sessionLeft:
            lockedDisplaySleepPolicy.reset()
            appUsage.interrupt()
            sessionIsActive = false
            refreshSystemState()
            usage.sample(at: now, active: false,
                         screenOn: systemState.display == .awake || systemState.display == .partiallyAsleep)
            queueStatusNotification()
        case .sessionEntered:
            lockedDisplaySleepPolicy.reset()
            sessionIsActive = true
            refreshUsageSample()
            queueStatusNotification()
        case .systemSlept:
            lockedDisplaySleepPolicy.reset()
            displaySleepGeneration = UUID()
            displaySleepSnapshot = .init(date: .distantPast, processIDs: nil)
            displaySleepGuard.reset()
            displaySleepProtection = respectDisplaySleepRequests ? .unknown : .disabled
            appUsage.interrupt()
            security.sleep()
            usage.sample(at: now, active: false, screenOn: false)
        case .systemWoke:
            pauseController.checkExpiry(idleMinutes: idleMinutes)
            refreshUsageSample()
            security.wake()
        default: break
        }
    }

    private func record(_ message: String) {
        lastError = nil
        lastAction = message
    }

    private func recordError(_ message: String) {
        lastError = message
        lastAction = "需要处理"
    }
}

private final class ProcessDiagnostics: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""

    func append(_ data: Data) {
        guard let value = String(data: data, encoding: .utf8) else { return }
        lock.lock()
        text = String((text + value).suffix(4096))
        lock.unlock()
    }

    var lastLine: String? {
        lock.lock()
        defer { lock.unlock() }
        return text
            .split(separator: "\n")
            .last
            .map(String.init)
    }
}
