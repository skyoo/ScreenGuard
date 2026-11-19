import SwiftUI

struct RemoteControlSettingsView: View {
    @ObservedObject var store: RemoteControlStore
    @ObservedObject var runtime: RemoteControlRuntime
    var body: some View {
        Form {
            Section("私信接收与命令") {
                Text("此页控制接收私信、回复及执行命令；“通知”页控制主动推送。关闭推送不会关闭私信，关闭各平台的私信控制立即停止对应接收器。仅支持用户与机器人的单聊，不执行群消息。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach([NotificationChannel.telegram, .feishu, .weCom]) { channel in
                RemoteControlEditor(channel: channel, store: store, runtime: runtime)
            }
        }.formStyle(.grouped).padding(.top, 12)
    }
}

private struct RemoteControlEditor: View {
    let channel: NotificationChannel
    @ObservedObject var store: RemoteControlStore
    @ObservedObject var runtime: RemoteControlRuntime
    @State private var enabled = false
    @State private var readOnly = true
    @State private var credentials = RemoteControlCredentials()
    @State private var users = ""
    @State private var loaded = false
    @State private var result = ""

    var body: some View {
        Section(channel.title + " 私信控制") {
            Toggle("接收私信并处理命令", isOn: $enabled)
                .onChange(of: enabled) { value in if loaded && !value { store.disable(channel); result = "私信接收已关闭" } }
            if channel == .telegram { ScreenGuardSecureInput("Bot Token", text: $credentials.token) }
            else {
                ScreenGuardTextInput(channel == .feishu ? "自建应用 App ID" : "智能机器人 Bot ID", text: $credentials.appID)
                ScreenGuardSecureInput(channel == .feishu ? "App Secret" : "机器人 Secret", text: $credentials.secret)
            }
            ScreenGuardTextInput(channel == .telegram ? "允许的 Telegram User ID（每行一个）" : (channel == .feishu ? "允许的用户 Open ID（ou_ 开头，每行一个）" : "允许的企业成员 UserID（每行一个）"), text: $users, axis: .vertical)
                .lineLimit(2...5)
            Toggle("只读模式 · 仅允许查询", isOn: $readOnly)
            Text("填写或修改后点击“保存并连接”生效；关闭接收开关立即生效。默认只读，白名单为空不允许连接。")
                .font(.caption).foregroundStyle(.secondary)
            Text(instructions).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("保存并连接") { save() }.buttonStyle(.borderedProminent)
                Button("重新连接") { runtime.reconnect(channel) }.disabled(!store.configuration(channel).enabled)
            }
            LabeledContent("接收状态", value: runtime.statuses[channel] ?? "已关闭私信控制")
            Text(runtime.health(channel)).font(.caption).foregroundStyle(.secondary)
            if !result.isEmpty { Text(result).font(.caption).textSelection(.enabled) }
        }
        .onAppear {
            let config = store.configuration(channel); enabled = config.enabled; readOnly = config.readOnly
            users = config.allowedUsers.joined(separator: "\n"); credentials = store.credentials(channel); loaded = true
        }
    }
    private var instructions: String {
        switch channel {
        case .telegram: return "通过 getUpdates 长轮询接收，无需公网地址。使用专用机器人，先向机器人发起私聊；白名单填用户数字 ID，不能用用户名或群 Chat ID。同一 Token 若已配置 Webhook 或被其他接收器占用会连接失败，不会自动删除 Webhook。"
        case .feishu: return "需企业自建应用开启机器人、长连接和接收消息事件，以及单聊接收、应用发消息权限。与通知页的群 Webhook 分别配置。"
        case .weCom: return "需企业微信智能机器人的 API 长连接模式，填写 Bot ID／Secret；群机器人 Webhook 只用于推送，不能作为私信接收凭据。"
        case .dingTalk: return ""
        }
    }
    private func save() {
        do {
            try store.save(channel, enabled: enabled, readOnly: readOnly, users: users, credentials: credentials)
            result = enabled ? "配置已保存，正在建立接收连接" : "配置已保存，私信接收关闭"
            ActivityLogStore.shared.record(.configurationChanged, source: .menu, detail: "\(channel.title) 私信控制配置已更新")
        } catch { result = error.localizedDescription }
    }
}
