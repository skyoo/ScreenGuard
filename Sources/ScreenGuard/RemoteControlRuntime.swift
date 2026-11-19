import Foundation

@MainActor
final class RemoteControlRuntime: ObservableObject {
    static let shared = RemoteControlRuntime()
    @Published private(set) var statuses: [NotificationChannel: String] = [:]
    private var processes: [NotificationChannel: Process] = [:]
    private var generations: [NotificationChannel: UUID] = [:]
    private var retries: [NotificationChannel: DispatchWorkItem] = [:]
    private var attempts: [NotificationChannel: Int] = [:]
    private var lastReceived: [NotificationChannel: Date] = [:]
    private var lastReplied: [NotificationChannel: Date] = [:]
    private var started = false

    func start() {
        guard !started else { return }; started = true
        RemoteControlStore.shared.onChange = { [weak self] channel in self?.reconnect(channel, reset: true) }
        for channel in [NotificationChannel.telegram, .feishu, .weCom] { reconnect(channel, reset: true) }
    }
    func stop() {
        for work in retries.values { work.cancel() }; retries.removeAll()
        let running = processes; processes.removeAll()
        generations.removeAll()
        for process in running.values { if process.isRunning { process.terminate() } }
    }
    func health(_ channel: NotificationChannel) -> String {
        "最近收信：\(lastReceived[channel].map { NotificationText.timestamp($0) } ?? "暂无")\n最近回复：\(lastReplied[channel].map { NotificationText.timestamp($0) } ?? "暂无")"
    }
    func reconnect(_ channel: NotificationChannel, reset: Bool = true) {
        retries.removeValue(forKey: channel)?.cancel()
        let generation = UUID(); generations[channel] = generation
        if let old = processes.removeValue(forKey: channel), old.isRunning {
            old.terminate()
            statuses[channel] = RemoteControlStore.shared.configuration(channel).enabled ? "等待旧接收器退出" : "已关闭私信控制"
            Task { [weak self] in
                await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .utility).async { old.waitUntilExit(); continuation.resume() }
                }
                guard let self, self.generations[channel] == generation else { return }
                self.launch(channel, reset: reset)
            }
            return
        }
        launch(channel, reset: reset)
    }

    private func launch(_ channel: NotificationChannel, reset: Bool) {
        if reset { attempts[channel] = 0 }
        let configuration = RemoteControlStore.shared.configuration(channel)
        guard configuration.enabled else { statuses[channel] = "已关闭私信控制"; return }
        let credentials = RemoteControlStore.shared.credentials(channel)
        do {
            _ = try RemoteControlValidation.users(configuration.allowedUsers.joined(separator: "\n"), channel: channel)
            try RemoteControlValidation.validate(credentials, channel: channel)
        } catch { statuses[channel] = "配置不完整：\(error.localizedDescription)"; return }
        guard let executable = DingTalkExecutable.url else { statuses[channel] = "未找到接收辅助进程"; return }
        let process = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
        let parser = DingTalkHelperOutputParser()
        process.executableURL = executable
        process.arguments = ["--remote-channel", channel.rawValue]
        process.standardInput = input; process.standardOutput = output; process.standardError = errors
        // Secrets travel only over stdin. Platform errors are deliberately not echoed.
        errors.fileHandleForReading.readabilityHandler = { handle in if handle.availableData.isEmpty { handle.readabilityHandler = nil } }
        output.fileHandleForReading.readabilityHandler = { [weak self, weak process] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            for line in parser.append(data) {
                guard let event = DingTalkHelperEvent.parse(line) else { continue }
                Task { @MainActor in
                    guard let self, let process, self.processes[channel] === process else { return }
                    switch event {
                    case .ready: self.statuses[channel] = "已连接"; self.attempts[channel] = 0
                    case .received: self.lastReceived[channel] = Date(); self.statuses[channel] = "已连接"
                    case .replied: self.lastReplied[channel] = Date(); self.objectWillChange.send()
                    case .replyFailed: self.statuses[channel] = "回复失败，请检查网络和应用发消息权限"
                    case let .audit(kind, detail, actor):
                        ActivityLogStore.shared.record(kind, source: channel.activitySource, detail: detail, actor: actor)
                    }
                }
            }
        }
        process.terminationHandler = { [weak self, weak process] _ in
            output.fileHandleForReading.readabilityHandler = nil; errors.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor in
                guard let self, let process, self.processes[channel] === process else { return }
                self.processes.removeValue(forKey: channel)
                guard RemoteControlStore.shared.configuration(channel).enabled else { self.statuses[channel] = "已关闭私信控制"; return }
                let attempt = min(6, (self.attempts[channel] ?? 0) + 1); self.attempts[channel] = attempt
                let delay = min(60.0, pow(2, Double(attempt)))
                self.statuses[channel] = "连接中断，\(Int(delay)) 秒后重试；请检查凭据、权限和网络"
                let work = DispatchWorkItem { [weak self] in self?.reconnect(channel, reset: false) }
                self.retries[channel] = work; DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        }
        do {
            let payload: [String: Any] = ["channel": channel.rawValue, "app_id": credentials.appID, "secret": credentials.secret,
                "token": credentials.token, "allowed_users": configuration.allowedUsers, "read_only": configuration.readOnly]
            let data = try JSONSerialization.data(withJSONObject: payload)
            try process.run(); processes[channel] = process; statuses[channel] = "正在连接"
            try input.fileHandleForWriting.write(contentsOf: data); try input.fileHandleForWriting.close()
            try? output.fileHandleForWriting.close(); try? errors.fileHandleForWriting.close()
        } catch {
            statuses[channel] = "辅助进程启动失败"
            output.fileHandleForReading.readabilityHandler = nil; errors.fileHandleForReading.readabilityHandler = nil
            try? input.fileHandleForWriting.close(); try? output.fileHandleForWriting.close(); try? errors.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }
    }
}

extension NotificationChannel {
    var activitySource: ActivitySource {
        switch self { case .dingTalk: return .dingTalk; case .telegram: return .telegram; case .feishu: return .feishu; case .weCom: return .weCom }
    }
}
