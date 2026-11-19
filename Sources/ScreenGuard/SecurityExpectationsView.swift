import SwiftUI

struct SecurityExpectationsView: View {
    @ObservedObject var security: SystemSecurityMonitor
    var body: some View {
        Section("安全设置与期望状态") {
            ForEach(security.securitySettings) { observation in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(observation.setting.title)
                        Spacer()
                        Text(observation.value.title).foregroundStyle(.secondary)
                    }
                    HStack {
                        Picker("期望", selection: Binding(get: { security.expectations.mode(for: observation.setting) }, set: { mode in
                            security.updateExpectations { $0.rules[observation.setting.rawValue] = mode }
                        })) {
                            Text("不判断").tag(SecurityExpectedMode.ignore)
                            Text(observation.setting == .passwordDelay ? "限制延迟" : "期望开启").tag(SecurityExpectedMode.enabled)
                            if observation.setting != .passwordDelay { Text("期望关闭").tag(SecurityExpectedMode.disabled) }
                        }.frame(maxWidth: 240)
                        Spacer()
                        let result = security.expectations.comparison(observation)
                        Text(result.title).font(.caption).foregroundStyle(color(result))
                    }
                    DisclosureGroup("核对位置") { Text(observation.setting.guidance).font(.caption).foregroundStyle(.secondary) }
                }
            }
            Stepper("密码延迟上限：\(security.expectations.maximumPasswordDelaySeconds) 秒", value: Binding(
                get: { security.expectations.maximumPasswordDelaySeconds },
                set: { value in security.updateExpectations { $0.maximumPasswordDelaySeconds = value } }), in: 0...86_400, step: 5)
            if let date = security.settingsCheckedAt { Text("访问/锁屏配置采样：\(NotificationText.timestamp(date))").font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button("打开共享设置") { open("x-apple.systempreferences:com.apple.Sharing-Settings.extension") }
                Button("打开锁定屏幕设置") { open("x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension") }
            }
            Text("只读比较，不修改系统设置。服务启动配置不代表正在监听或公网可达；屏幕共享服务可能同时用于远程管理。未读到密码偏好时显示未知；延迟仅在要求密码开启时有效。远程访问默认不判断，可将长期启用 SSH 设为期望开启。四项防护仍按各自最近检查时间展示。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private func color(_ result: SecurityCompliance) -> Color {
        switch result { case .matches: return .green; case .deviates: return .orange; case .unknown, .ignored: return .secondary }
    }
    private func open(_ address: String) { if let url = URL(string: address) { NSWorkspace.shared.open(url) } }
}
