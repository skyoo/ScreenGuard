import SwiftUI

struct DeviceStateView: View {
    @ObservedObject var devices: DeviceStateMonitor
    var body: some View {
        Form {
            Section("网络") {
                Toggle("记录网络状态变化", isOn: Binding(get: { devices.networkEnabled }, set: { devices.configure("network", enabled: $0) }))
                LabeledContent("当前状态", value: devices.networkStatus)
                notificationToggle("网络变化通知", "network")
                Text("观察默认网络路径及本机活跃接口的 IPv4／IPv6，地址变化也记录。接口地址可能包含 VPN／虚拟接口，不代表互联网一定可达；不查询公网出口 IP，不读取 SSID、流量或通信内容。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("蓝牙") {
                Toggle("采集蓝牙与已配对设备状态", isOn: Binding(get: { devices.bluetoothEnabled }, set: { devices.configure("bluetooth", enabled: $0) }))
                LabeledContent("当前状态", value: devices.bluetoothStatus)
                ForEach(devices.sample?.bluetooth?.connected ?? []) { device in Text(device.name) }
                notificationToggle("蓝牙变化通知", "bluetooth")
                Text("默认关闭，首次开启可能请求系统蓝牙权限。仅查看系统可见的已配对连接，不扫描附近设备；部分低功耗设备可能不可见。设备名称会进入时间线，启用通知后也会发送到通知渠道。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("蓝牙隐私设置") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!)
                }
            }
            Section("电池") {
                Toggle("记录内置电池与电源变化", isOn: Binding(get: { devices.batteryEnabled }, set: { devices.configure("battery", enabled: $0) }))
                LabeledContent("当前状态", value: devices.batteryStatus)
                Stepper("低电量阈值：\(devices.lowBatteryThreshold)%", value: Binding(get: { devices.lowBatteryThreshold }, set: { devices.setLowBatteryThreshold($0) }), in: 5...50)
                notificationToggle("低电量与充电变化通知", "battery")
                Text("记录外接电源、充电开始／停止／充满和低电量。电量超过阈值 5% 或接入电源后重新允许低电量提醒；普通电量百分比变化不产生事件。无内置电池的 Mac 显示不适用。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("采样与通知") {
                Text("约 15 秒采样。首次、重新开启或超过 90 秒中断后建立基线，不补造期间变化。读取失败显示未知；三类通知默认关闭，还需启用通知渠道和场景中的设备变化分类。时间线可按“设备”筛选。")
                    .font(.caption).foregroundStyle(.secondary)
                if let sample = devices.sample { LabeledContent("采样时间", value: NotificationText.timestamp(sample.date)) }
                LabeledContent("最近通知", value: devices.result)
                Button("刷新状态") { devices.refresh() }
            }
        }
        .formStyle(.grouped).padding(.top, 12)
    }
    private func notificationToggle(_ title: String, _ kind: String) -> some View {
        Toggle(title, isOn: Binding(get: { devices.notificationsEnabled(kind) }, set: { devices.setNotifications(kind, enabled: $0) }))
    }
}
