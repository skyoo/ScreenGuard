import SwiftUI

struct NotificationSettingsView: View {
    @ObservedObject var channels: NotificationChannelStore
    @ObservedObject var policy: NotificationPolicyStore
    @AppStorage("screenGuard.report.daily") private var daily = false
    @AppStorage("screenGuard.report.weekly") private var weekly = false
    @AppStorage("screenGuard.report.monthly") private var monthly = false
    @AppStorage("screenGuard.notification.stateChanges") private var stateChanges = true
    @AppStorage("screenGuard.notification.lastResult") private var result = "尚未发送"
    @State private var scene: NotificationScene = .daily

    var body: some View {
        Form {
            Section("通知渠道") {
                Text("本页仅设置主动推送，可同时启用多个渠道。四个平台的私信接收和命令执行在“远程控制”页独立配置。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("通过钉钉推送", isOn: Binding(get: { channels.enabled(.dingTalk) }, set: {
                    try? channels.save(.dingTalk, enabled: $0, credentials: RobotCredentials())
                }))
                Text("钉钉需先配置企业机器人；关闭此处的推送开关仍可接收私信命令。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach([NotificationChannel.weCom, .feishu, .telegram]) { channel in
                RobotChannelEditor(channel: channel, store: channels)
            }
            Section("状态与定时报告") {
                Toggle("屏幕与会话状态变化", isOn: $stateChanges)
                Toggle("日报 · 每天 09:00", isOn: $daily)
                Toggle("周报 · 周一 09:00", isOn: $weekly)
                Toggle("月报 · 每月 1 日 09:00", isOn: $monthly)
                LabeledContent("最近推送", value: result)
                Button("向已启用渠道发送测试通知") {
                    OutboundNotification.send(.test) { _ in }
                }
            }
            Section("通知场景") {
                Toggle("启用夜间场景", isOn: Binding(get: { policy.preferences.nightEnabled }, set: { value in
                    policy.update { $0.nightEnabled = value }
                }))
                HStack {
                    minutePicker("开始", value: policy.preferences.nightStart) { value in policy.update { $0.nightStart = value } }
                    minutePicker("结束", value: policy.preferences.nightEnd) { value in policy.update { $0.nightEnd = value } }
                }
                Picker("编辑场景", selection: $scene) {
                    ForEach(NotificationScene.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
                ForEach(NotificationCategory.allCases) { category in
                    Toggle(category.title, isOn: Binding(get: { policy.preferences.allows(category, in: scene) }, set: { value in
                        policy.update { $0.set(category, in: scene, enabled: value) }
                    }))
                }
                Button("应用本场景推荐规则") { policy.update { $0.recommend(scene) } }
                Text("关闭分类后仍保留记录，并取消该分类尚未提交的安全通知。离开布防优先于夜间；开始与结束相同表示全天按日常场景。手动查询、测试和定时使用报告不受分类过滤。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(.top, 12)
    }

    private func minutePicker(_ title: String, value: Int, update: @escaping (Int) -> Void) -> some View {
        DatePicker(title, selection: Binding(get: {
            Calendar.current.date(bySettingHour: value / 60, minute: value % 60, second: 0, of: Date()) ?? Date()
        }, set: { date in
            update(Calendar.current.component(.hour, from: date) * 60 + Calendar.current.component(.minute, from: date))
        }), displayedComponents: .hourAndMinute)
    }
}

private struct RobotChannelEditor: View {
    let channel: NotificationChannel
    @ObservedObject var store: NotificationChannelStore
    @State private var enabled = false
    @State private var credentials = RobotCredentials()
    @State private var result = ""
    @State private var testing = false

    var body: some View {
        Section(channel.title) {
            DisclosureGroup("连接配置") {
                Toggle("启用\(channel.title)推送", isOn: $enabled)
                if channel == .telegram {
                    ScreenGuardSecureInput("Bot Token", text: $credentials.token)
                    ScreenGuardTextInput("Chat ID（私聊、群组或 @频道）", text: $credentials.chatID)
                    ScreenGuardTextInput("话题 ID（可选）", text: $credentials.topicID)
                    Text("使用 @BotFather 创建机器人。私聊先向机器人发送 /start；群组或频道需先加入机器人并授予发送权限。本机需能连接 api.telegram.org。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ScreenGuardSecureInput("群机器人 Webhook", text: $credentials.webhook)
                    if channel == .feishu { ScreenGuardSecureInput("签名密钥（启用签名校验时必填）", text: $credentials.secret) }
                    Text(channel == .weCom ? "在企业微信群中添加群机器人，复制 Webhook。" : "在飞书群中添加自定义机器人，复制 v2 Webhook；机器人开启签名校验后，填入对应密钥。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("保存") { save() }
                    Button(testing ? "发送中…" : "保存并测试") {
                        guard enabled, save() else { return }
                        testing = true
                        NotificationDispatcher.shared.send(.test, only: channel) { error in
                            testing = false; result = error.map { "测试失败：\($0)" } ?? "测试消息已提交，请核对目标会话"
                        }
                    }.disabled(!enabled || testing)
                }
                if !result.isEmpty { Text(result).font(.caption).textSelection(.enabled) }
                Text("Webhook、Token、Chat ID 和签名密钥保存在 macOS Keychain。仅保存不会发送测试消息。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ChannelResult(channel: channel)
        }
        .onAppear { enabled = store.enabled(channel); credentials = store.credentials(channel) }
    }

    @discardableResult
    private func save() -> Bool {
        credentials.webhook = credentials.webhook.trimmingCharacters(in: .whitespacesAndNewlines)
        credentials.token = credentials.token.trimmingCharacters(in: .whitespacesAndNewlines)
        credentials.chatID = credentials.chatID.trimmingCharacters(in: .whitespacesAndNewlines)
        credentials.topicID = credentials.topicID.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try store.save(channel, enabled: enabled, credentials: credentials)
            ActivityLogStore.shared.record(.configurationChanged, source: .menu, detail: "\(channel.title)通知配置已保存，\(enabled ? "启用" : "停用")")
            result = "已保存"; return true
        } catch { result = error.localizedDescription; return false }
    }
}

private struct ChannelResult: View {
    @AppStorage private var result: String
    init(channel: NotificationChannel) {
        _result = AppStorage(wrappedValue: "尚未发送", "screenGuard.notification.channel.\(channel.rawValue).result")
    }
    var body: some View { Text(result).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
}

struct MonitoringPauseSettings: View {
    @ObservedObject var model: ScreenGuardModel
    @State private var minutes = 30
    @State private var until = Date().addingTimeInterval(1800)
    var body: some View {
        Section("定时暂停") {
            if !model.isMonitoring { Text(model.pauseDescription).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Stepper("暂停 \(minutes) 分钟", value: $minutes, in: 1...1440)
                Button("按时长暂停") { model.pause(.minutes(minutes)) }
            }
            HStack {
                DatePicker("暂停到", selection: $until, displayedComponents: .hourAndMinute)
                Button("按时刻暂停") {
                    model.pause(.clock(hour: Calendar.current.component(.hour, from: until), minute: Calendar.current.component(.minute, from: until)))
                }
            }
            HStack {
                Button("无限期暂停") { model.setMonitoring(false) }
                Button("立即恢复") { model.setMonitoring(true) }.disabled(model.isMonitoring)
            }
            Text("指定时刻取本地时间下一次到达；到期在轮询、唤醒或启动时恢复，并重新等待完整空闲阈值。暂停期间安全记录继续。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
