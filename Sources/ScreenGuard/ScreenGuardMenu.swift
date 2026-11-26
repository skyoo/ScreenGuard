import SwiftUI

struct ScreenGuardMenu: View {
    @AppStorage("screenGuard.settingsTab") private var settingsTab = 0
    @ObservedObject var model: ScreenGuardModel
    @ObservedObject var usage: UsageStore
    @ObservedObject var activity: ActivityLogStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            monitoring
            if !model.isMonitoring {
                Text(model.pauseDescription).font(.caption).foregroundStyle(.secondary)
            } else if !model.displaySleepProtection.allowsAutomaticAction {
                Text(model.displaySleepProtection.description).font(.caption).foregroundStyle(.secondary)
            }
            Menu("定时暂停") {
                ForEach([15, 30, 60, 120], id: \.self) { minutes in
                    Button("暂停 \(minutes) 分钟") { model.pause(.minutes(minutes)) }
                }
                Button("指定暂停时间…") { showSettings(tab: 0) }
                Button("无限期暂停") { model.setMonitoring(false) }
                Button("立即恢复") { model.setMonitoring(true) }.disabled(model.isMonitoring)
            }
            Divider()
            systemStatus
            controls
            Divider()
            usageSummary
            timelineLink
            Button { showSettings(tab: 4) } label: {
                Label("系统安全与离开布防", systemImage: "shield.lefthalf.filled")
                    .font(.subheadline)
            }
            .buttonStyle(.plain)
            dingTalkStatus
            Divider()
            footer
        }
        .padding(18)
        .frame(width: 330)
        .onAppear {
            model.refreshAccessibilityPermission()
            model.refreshSystemState()
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("ScreenGuard")
                    .font(.headline)
                Text("v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "开发版")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                showSettings(tab: 0)
            } label: {
                Image(systemName: "gearshape")
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .help("设置")
        }
    }

    private var monitoring: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.isMonitoring ? "自动监控中" : "自动监控已暂停")
                    .font(.subheadline.weight(.medium))
                Text("空闲 \(model.idleMinutes) 分钟后\(model.idleAction.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Toggle("自动监控", isOn: Binding(
                get: { model.isMonitoring },
                set: { model.setMonitoring($0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .help(model.isMonitoring ? "暂停自动监控" : "恢复自动监控")
        }
    }

    private var systemStatus: some View {
        HStack(spacing: 12) {
            statusItem("display", title: "显示器", value: model.systemState.displayDescription)
            statusItem("lock", title: "会话", value: model.systemState.lockDescription)
        }
    }

    private func statusItem(_ symbol: String, title: String, value: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.subheadline.weight(.medium))
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            actionButton("熄屏", symbol: "display") { model.screenSleepNow() }
            actionButton("锁屏", symbol: "lock.fill") { model.lockNow() }
            actionButton("锁屏并熄屏", symbol: "lock.display") { model.lockAndSleepNow() }
        }
    }

    private func actionButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.title3)
                Text(title)
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 56)
        }
        .buttonStyle(.bordered)
        .help(title)
    }

    private var usageSummary: some View {
        Button {
            showSettings(tab: 2)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chart.bar.xaxis")
                    .foregroundStyle(.secondary)
                Text("今日互动")
                Spacer()
                Text(UsageStore.formatDuration(usage.day(on: Date()).activeSeconds))
                    .fontWeight(.medium)
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .font(.subheadline)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("查看使用统计")
    }

    private var timelineLink: some View {
        Button {
            showSettings(tab: 3)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(.secondary)
                Text("事件时间线")
                Spacer()
                Text("\(activity.events.count) 条")
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .font(.subheadline)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("查看屏幕、会话和操作事件")
    }

    private var dingTalkStatus: some View {
        HStack(spacing: 8) {
            Image(systemName: "message")
                .foregroundStyle(model.dingTalkEnabled ? .green : .secondary)
            Text("钉钉")
            Spacer()
            Text(model.dingTalkEnabled ? model.dingTalkStatus : "已关闭")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(.caption)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.lastError ?? model.lastAction)
                .font(.caption)
                .foregroundStyle(model.lastError == nil ? Color.secondary : Color.red)
                .lineLimit(2)
            HStack(spacing: 12) {
                Text("空闲 \(model.idleDescription)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                GitHubProjectLink()
                Button("退出") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.link)
            }
        }
    }

    private func showSettings(tab: Int) {
        settingsTab = tab
        SettingsWindowController.shared.show(model: model, usage: usage, activity: activity)
    }
}
