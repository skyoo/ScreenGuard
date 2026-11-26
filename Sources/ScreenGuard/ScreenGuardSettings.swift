import SwiftUI

struct ScreenGuardSettings: View {
    @AppStorage("screenGuard.settingsTab") private var selectedTab = 0
    @AppStorage("screenGuard.report.daily") private var dailyReport = false
    @AppStorage("screenGuard.report.weekly") private var weeklyReport = false
    @AppStorage("screenGuard.report.monthly") private var monthlyReport = false
    @AppStorage("screenGuard.notification.stateChanges") private var stateNotifications = true
    @AppStorage("screenGuard.notification.lastResult") private var notificationResult = "尚未发送"
    @AppStorage("screenGuard.dingtalk.health.lastNotificationAt") private var notificationLastAt = 0.0
    @ObservedObject var model: ScreenGuardModel
    @ObservedObject var usage: UsageStore
    @ObservedObject var activity: ActivityLogStore

    var body: some View {
        TabView(selection: $selectedTab) {
            generalSettings
                .tabItem { Label("常规", systemImage: "slider.horizontal.3") }
                .tag(0)
            remoteSettings
                .tabItem { Label("远程控制", systemImage: "message") }
                .tag(1)
            NotificationSettingsView(channels: .shared, policy: model.security.notificationPolicy)
                .tabItem { Label("通知", systemImage: "bell") }
                .tag(5)
            UsageStatisticsView(usage: usage, security: model.security)
                .tabItem { Label("统计", systemImage: "chart.bar.xaxis") }
                .tag(2)
            ActivityTimelineView(activity: activity)
                .tabItem { Label("时间线", systemImage: "clock.arrow.circlepath") }
                .tag(3)
            SystemSecurityView(security: model.security, model: model, activity: activity)
                .tabItem { Label("系统安全", systemImage: "shield.lefthalf.filled") }
                .tag(4)
            DeviceStateView(devices: .shared)
                .tabItem { Label("设备", systemImage: "laptopcomputer") }
                .tag(6)
        }
        .textFieldStyle(ScreenGuardTextFieldStyle())
        .datePickerStyle(.stepperField)
        .frame(minWidth: 600, minHeight: 450)
    }

    private var remoteSettings: some View {
        VStack(spacing: 0) {
            Picker("平台", selection: $remotePlatform) {
                Text("钉钉").tag(0)
                Text("其他平台").tag(1)
            }.pickerStyle(.segmented).padding(.horizontal, 24).padding(.top, 12)
            if remotePlatform == 0 { dingTalkSettings }
            else { RemoteControlSettingsView(store: .shared, runtime: .shared) }
        }
    }
    @State private var remotePlatform = 0

    private var generalSettings: some View {
        Form {
            Section("自动控制") {
                Toggle("启用自动监控", isOn: Binding(
                    get: { model.isMonitoring },
                    set: { model.setMonitoring($0) }
                ))
                Picker("空闲后执行", selection: Binding(
                    get: { model.idleAction },
                    set: { model.idleAction = $0 }
                )) {
                    ForEach(ScreenGuardModel.IdleAction.allCases, id: \.self) { action in
                        Text(action.title).tag(action)
                    }
                }
                .pickerStyle(.segmented)
                Stepper(value: $model.idleMinutes, in: 1...120) {
                    Text("空闲阈值：\(model.idleMinutes) 分钟")
                }
                Stepper(value: $model.lockedDisplaySleepMinutes, in: 1...30) {
                    Text("锁屏后熄屏：\(model.lockedDisplaySleepMinutes) 分钟")
                }
                Text("锁屏后单独计时，到期不受视频保护或键鼠活动影响。重新唤醒锁屏界面后重新计时；暂停自动监控时不执行。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            DisplaySleepProtectionSettings(model: model, rules: model.displaySleepRules)

            MonitoringPauseSettings(model: model)

            Section("锁屏权限") {
                HStack(spacing: 8) {
                    Image(systemName: model.accessibilityGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(model.accessibilityGranted ? .green : .orange)
                    Text(model.accessibilityGranted ? "辅助功能权限已就绪" : "需要辅助功能权限")
                    Spacer()
                    if !model.accessibilityGranted {
                        Button("打开系统设置") { model.requestAccessibilityPermission() }
                    }
                }
            }

            Section("关于 ScreenGuard") {
                LabeledContent("项目主页") {
                    GitHubProjectLink()
                }
            }
        }
        .formStyle(.grouped)
        .padding(.top, 12)
        .onAppear { model.refreshAccessibilityPermission() }
    }

    private var dingTalkSettings: some View {
        Form {
            Section("钉钉机器人连接") {
                Text("本页接收私信命令；主动推送请在“通知”页设置。关闭推送仍可接收私信；关闭下方连接开关会停用钉钉接收及依赖此配置的钉钉推送。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("允许钉钉远程控制", isOn: Binding(
                    get: { model.dingTalkEnabled },
                    set: { model.setDingTalkEnabled($0) }
                ))
                ScreenGuardTextInput("Client ID", text: $model.dingTalkClientID)
                ScreenGuardSecureInput("Client Secret", text: $model.dingTalkSecretInput)
                HStack(alignment: .top) {
                    Text("Staff ID 白名单")
                    Spacer()
                    TextEditor(text: $model.dingTalkStaffIDs)
                        .font(.body)
                        .frame(width: 300, height: 88)
                        .screenGuardEditorSurface()
                }
            }

            Section("安全策略") {
                Toggle("只读模式 · 仅允许查询", isOn: Binding(
                    get: { model.dingTalkReadOnly },
                    set: { model.dingTalkReadOnly = $0; model.saveDingTalkConfiguration() }
                ))
                Text("每个账号两秒内允许一条命令。相同消息在 24 小时内只执行一次。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("连接状态") {
                HStack(spacing: 8) {
                    Image(systemName: model.dingTalkConnectionState.symbol)
                        .foregroundStyle(connectionColor)
                    Text(model.dingTalkConnectionState.title)
                        .fontWeight(.medium)
                    Text(model.dingTalkStatus)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                healthSummary
                HStack {
                    Button("保存并连接") { model.saveDingTalkConfiguration() }
                        .buttonStyle(.borderedProminent)
                    Button("重新连接") { model.reconnectDingTalk() }
                        .disabled(!model.dingTalkEnabled)
                    Button("发送测试通知") { model.sendTestNotification() }
                        .disabled(!model.dingTalkEnabled)
                    Button("发送当前状态") { model.sendCurrentStatusNotification() }
                        .disabled(!model.dingTalkEnabled)
                }
                LabeledContent("主动通知", value: notificationResult)
                if notificationLastAt > 0 {
                    LabeledContent("最近通知", value: timestamp(Date(timeIntervalSince1970: notificationLastAt)))
                }
            }
        }
        .formStyle(.grouped)
        .padding(.top, 12)
    }

    private var healthSummary: some View {
        VStack(alignment: .leading, spacing: 5) {
            healthRow("最近连接", model.dingTalkLastConnectedAt)
            healthRow("最近收信", model.dingTalkLastReceivedAt,
                      suffix: "（\(model.dingTalkReceivedCount) 条）")
            healthRow("最近回复", model.dingTalkLastRepliedAt,
                      suffix: "（\(model.dingTalkRepliedCount) 条）")
            if let error = model.dingTalkLastError, !error.isEmpty {
                LabeledContent("最近错误", value: error)
                    .foregroundStyle(.red)
            }
        }
        .font(.caption)
    }

    private func healthRow(_ title: String, _ date: Date?, suffix: String = "") -> some View {
        LabeledContent(title, value: "\(date.map(timestamp) ?? "暂无")\(suffix)")
    }

    private func timestamp(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    private var connectionColor: Color {
        switch model.dingTalkConnectionState {
        case .connected: return .green
        case .connecting, .reconnecting: return .orange
        case .disconnected: return .red
        case .disabled, .notConfigured: return .secondary
        }
    }
}
