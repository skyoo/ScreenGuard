import AppKit
import Combine
import CoreBluetooth
import IOBluetooth
import IOKit.ps
import Network

enum DeviceStateReader {
    static func battery() -> (BatteryDeviceState?, String) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return (nil, "电源信息读取失败")
        }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            guard let state = battery(description) else { return (nil, "电池状态未知") }
            return (state, state.summary)
        }
        return (nil, "无内置电池")
    }

    static func battery(_ values: [String: Any]) -> BatteryDeviceState? {
        guard let capacity = values[kIOPSCurrentCapacityKey] as? Int,
              let maximum = values[kIOPSMaxCapacityKey] as? Int, maximum > 0, capacity >= 0, capacity <= maximum,
              let source = values[kIOPSPowerSourceStateKey] as? String,
              source == kIOPSACPowerValue || source == kIOPSBatteryPowerValue,
              let charging = powerFlag(values[kIOPSIsChargingKey]) else { return nil }
        let charged = powerFlag(values[kIOPSIsChargedKey]) == true
        return .init(percent: Int((Double(capacity) / Double(maximum) * 100).rounded()),
                     externalPower: source == kIOPSACPowerValue, charging: charging, charged: charged)
    }

    private static func powerFlag(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, number.doubleValue == 0 || number.doubleValue == 1 else { return nil }
        return number.boolValue
    }

    static func bluetooth() -> (BluetoothDeviceState?, String) {
        guard CBCentralManager.authorization == .allowedAlways else {
            return (nil, CBCentralManager.authorization == .notDetermined ? "等待蓝牙授权" : "未获得蓝牙权限，请在系统设置中允许")
        }
        guard let controller = IOBluetoothHostController.default() else { return (nil, "蓝牙控制器不可读") }
        let power = controller.powerState.rawValue
        guard power == 0 || power == 1 else { return (nil, "蓝牙电源状态未知") }
        guard power == 1 else { return (.init(powered: false, connected: []), "已关闭") }
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return (nil, "蓝牙设备列表不可读") }
        var devices: [String: BluetoothDeviceState.Device] = [:]
        for device in paired where device.isConnected() {
            guard let address = device.addressString, !address.isEmpty else { continue }
            devices[address] = .init(id: address, name: NotificationText.singleLine(device.name ?? "未命名设备", limit: 120))
        }
        let state = BluetoothDeviceState(powered: true, connected: devices.values.sorted { $0.id < $1.id })
        return (state, state.summary)
    }
}

@MainActor
final class DeviceStateMonitor: NSObject, ObservableObject, CBCentralManagerDelegate {
    static let shared = DeviceStateMonitor()
    @Published private(set) var sample: DeviceStateSample?
    @Published private(set) var networkStatus = "尚未采样"
    @Published private(set) var bluetoothStatus = "未开启采集"
    @Published private(set) var batteryStatus = "尚未采样"
    @Published private(set) var result = "尚无设备通知"
    @Published private(set) var recent: [DeviceStateChange] = []
    @Published private(set) var bluetoothEnabled: Bool
    @Published private(set) var networkEnabled: Bool
    @Published private(set) var batteryEnabled: Bool
    private let defaults: UserDefaults
    private let activity: ActivityLogStore
    private let sender: (DingTalkNotification.Event, @escaping (String?) -> Void) -> Void
    private let allowsNotification: (Date) -> Bool
    private var tracker = DeviceStateTracker()
    private var network: NetworkDeviceState?
    private var pathMonitor: NWPathMonitor?
    private var timer: Timer?
    private var central: CBCentralManager?
    private var started = false
    private var reading = false
    private var configurationGeneration = UUID()

    init(defaults: UserDefaults = .standard, activity: ActivityLogStore = .shared,
         sender: ((DingTalkNotification.Event, @escaping (String?) -> Void) -> Void)? = nil,
         allowsNotification: ((Date) -> Bool)? = nil) {
        self.defaults = defaults; self.activity = activity
        self.sender = sender ?? { OutboundNotification.send($0, completion: $1) }
        self.allowsNotification = allowsNotification ?? { date in
            let preferences = SystemSecurityMonitor.shared.notificationPolicy.preferences
            let scene = preferences.scene(at: date, away: SystemSecurityMonitor.shared.away.requestedAt != nil)
            return preferences.allows(.device, in: scene)
        }
        bluetoothEnabled = defaults.bool(forKey: "screenGuard.device.bluetooth.monitor")
        networkEnabled = defaults.object(forKey: "screenGuard.device.network.monitor") as? Bool ?? true
        batteryEnabled = defaults.object(forKey: "screenGuard.device.battery.monitor") as? Bool ?? true
        super.init()
        tracker.lowBatteryThreshold = lowBatteryThreshold
    }

    var lowBatteryThreshold: Int { min(50, max(5, defaults.object(forKey: "screenGuard.device.battery.threshold") as? Int ?? 20)) }
    func setLowBatteryThreshold(_ value: Int) {
        defaults.set(min(50, max(5, value)), forKey: "screenGuard.device.battery.threshold")
        tracker.lowBatteryThreshold = lowBatteryThreshold; tracker.reset(); objectWillChange.send()
    }
    func notificationsEnabled(_ kind: String) -> Bool { defaults.bool(forKey: "screenGuard.device.\(kind).notify") }
    func setNotifications(_ kind: String, enabled: Bool) {
        defaults.set(enabled, forKey: "screenGuard.device.\(kind).notify"); objectWillChange.send()
        activity.record(.configurationChanged, source: .menu, detail: "设备 \(kind) 通知\(enabled ? "已开启" : "已关闭")")
    }

    func configure(_ kind: String, enabled: Bool) {
        defaults.set(enabled, forKey: "screenGuard.device.\(kind).monitor")
        switch kind {
        case "bluetooth": bluetoothEnabled = enabled; if enabled && started { requestBluetoothIfNeeded() }
        case "network": networkEnabled = enabled
        case "battery": batteryEnabled = enabled
        default: return
        }
        tracker.reset()
        configurationGeneration = UUID()
        activity.record(.configurationChanged, source: .menu, detail: "设备 \(kind) 采集\(enabled ? "已开启" : "已关闭")")
        if started { refresh() }
    }

    func start() {
        guard !started else { return }; started = true
        let monitor = NWPathMonitor(); pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let names: [(NWInterface.InterfaceType, String)] = [(.wifi, "Wi-Fi"), (.wiredEthernet, "有线"), (.cellular, "蜂窝"), (.other, "其他接口")]
            let interfaces = names.filter { path.usesInterfaceType($0.0) }.map(\.1)
            let state: NetworkDeviceState? = path.status == .requiresConnection ? nil :
                NetworkDeviceState(connected: path.status == .satisfied, interfaces: interfaces.isEmpty ? ["默认路径"] : interfaces)
            Task { @MainActor [weak self] in self?.network = state }
        }
        monitor.start(queue: DispatchQueue(label: "local.skyoo.ScreenGuard.network-state"))
        if bluetoothEnabled { requestBluetoothIfNeeded() }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func requestBluetoothIfNeeded() {
        if CBCentralManager.authorization == .notDetermined, central == nil {
            central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
    }
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor [weak self] in self?.refresh() }
    }

    func refresh() {
        guard !reading else { return }
        reading = true
        let generation = configurationGeneration, readBattery = batteryEnabled, readBluetooth = bluetoothEnabled, readNetwork = networkEnabled
        Task { [weak self] in
            // Native framework queries may wait for a system service. Keep them off
            // the UI/command thread, and discard results from obsolete settings.
            let result = await Task.detached(priority: .utility) {
                let start = Date()
                let battery = readBattery ? DeviceStateReader.battery() : (nil, "未开启采集")
                let bluetooth = readBluetooth ? DeviceStateReader.bluetooth() : (nil, "未开启采集")
                let addresses = readNetwork ? LocalNetworkAddresses.read() : nil
                return (battery, bluetooth, Date().timeIntervalSince(start), addresses)
            }.value
            guard let self else { return }; self.reading = false
            guard generation == self.configurationGeneration else { self.refresh(); return }
            let timely = (0...10).contains(result.2)
            self.batteryStatus = timely ? result.0.1 : "本次采样耗时过长，状态未知"
            self.bluetoothStatus = timely ? result.1.1 : "本次采样耗时过长，状态未知"
            self.network?.addresses = result.3
            self.networkStatus = self.networkEnabled ? (self.network?.summary ?? "网络路径尚未确认") : "未开启采集"
            self.apply(.init(date: Date(), network: self.networkEnabled ? self.network : nil,
                             bluetooth: timely ? result.1.0 : nil, battery: timely ? result.0.0 : nil))
        }
    }

    func apply(_ sample: DeviceStateSample) {
        self.sample = sample
        let changes = tracker.apply(sample)
        guard !changes.isEmpty else { return }
        recent = Array((changes + recent).prefix(20))
        for change in changes {
            activity.record(change.kind, source: .system, detail: change.detail, at: sample.date)
        }
        let notify = changes.filter { notificationsEnabled($0.kind == .networkChanged ? "network" : ($0.kind == .bluetoothChanged ? "bluetooth" : "battery")) }
        guard !notify.isEmpty, allowsNotification(sample.date) else { return }
        let message = "📡 设备状态变化\n事件时间：\(NotificationText.timestamp(sample.date))\n" + notify.map(\.detail).joined(separator: "\n")
        sender(.status(message)) { [weak self] error in self?.result = error.map { "设备通知失败：\($0)" } ?? "设备变化已提交通知" }
    }

    var report: String {
        "设备状态 · \(sample.map { NotificationText.timestamp($0.date) } ?? "尚未采样")\n网络：\(networkStatus)\n蓝牙：\(bluetoothStatus)\n电池：\(batteryStatus)"
    }
}
