import Foundation

struct NetworkDeviceState: Equatable {
    let connected: Bool
    let interfaces: [String]
    var addresses: [String]?
    var summary: String {
        let path = connected ? "已连接 · " + interfaces.joined(separator: "、") : "未连接"
        return path + " · " + (addresses.map { $0.isEmpty ? "无活跃接口地址" : $0.joined(separator: "；") } ?? "接口 IP 未确认")
    }
}

struct BluetoothDeviceState: Equatable {
    struct Device: Equatable, Identifiable {
        let id: String
        let name: String
    }
    let powered: Bool
    let connected: [Device]
    var summary: String { powered ? "已开启 · \(connected.count) 台已配对设备连接" : "已关闭" }
}

struct BatteryDeviceState: Equatable {
    let percent: Int
    let externalPower: Bool
    let charging: Bool
    let charged: Bool
    var summary: String {
        "\(percent)% · " + (externalPower ? (charging ? "正在充电" : (charged ? "已充满" : "外接电源，未充电")) : "电池供电")
    }
}

struct DeviceStateSample {
    let date: Date
    var network: NetworkDeviceState?
    var bluetooth: BluetoothDeviceState?
    var battery: BatteryDeviceState?
}

struct DeviceStateChange {
    let kind: ActivityKind
    let detail: String
}

struct DeviceStateTracker {
    private var previous: DeviceStateSample?
    private var lowBattery = false
    var lowBatteryThreshold = 20

    mutating func reset() { previous = nil; lowBattery = false }

    mutating func apply(_ sample: DeviceStateSample) -> [DeviceStateChange] {
        defer { previous = sample }
        guard let old = previous, (0...90).contains(sample.date.timeIntervalSince(old.date)) else {
            lowBattery = sample.battery.map { !$0.externalPower && $0.percent <= lowBatteryThreshold } ?? false
            return []
        }
        var changes: [DeviceStateChange] = []
        if let before = old.network, let after = sample.network,
           before.connected != after.connected || before.interfaces != after.interfaces ||
            (before.addresses != nil && after.addresses != nil && before.addresses != after.addresses) {
            changes.append(.init(kind: .networkChanged, detail: "网络：\(before.summary) → \(after.summary)"))
        }
        if let before = old.bluetooth, let after = sample.bluetooth {
            if before.powered != after.powered {
                changes.append(.init(kind: .bluetoothChanged, detail: "蓝牙\(after.powered ? "已开启" : "已关闭")"))
            }
            let prior = Dictionary(uniqueKeysWithValues: before.connected.map { ($0.id, $0.name) })
            let current = Dictionary(uniqueKeysWithValues: after.connected.map { ($0.id, $0.name) })
            let added = Set(current.keys).subtracting(prior.keys).sorted().compactMap { current[$0] }
            let removed = Set(prior.keys).subtracting(current.keys).sorted().compactMap { prior[$0] }
            if !added.isEmpty { changes.append(.init(kind: .bluetoothChanged, detail: "蓝牙设备已连接：" + added.joined(separator: "、"))) }
            if !removed.isEmpty { changes.append(.init(kind: .bluetoothChanged, detail: "蓝牙设备已断开：" + removed.joined(separator: "、"))) }
        }
        if let after = sample.battery {
            if let before = old.battery {
                if before.externalPower != after.externalPower || before.charging != after.charging || before.charged != after.charged {
                    changes.append(.init(kind: .batteryChanged, detail: "电池：\(before.summary) → \(after.summary)"))
                }
                if !lowBattery && !after.externalPower && after.percent <= lowBatteryThreshold {
                    changes.append(.init(kind: .batteryLow, detail: "低电量：\(after.percent)% · 电池供电（阈值 \(lowBatteryThreshold)%）"))
                    lowBattery = true
                }
            } else {
                lowBattery = !after.externalPower && after.percent <= lowBatteryThreshold
            }
            if after.externalPower || after.percent >= lowBatteryThreshold + 5 { lowBattery = false }
        }
        return changes
    }
}
