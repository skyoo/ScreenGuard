import Foundation
import Darwin
import IOKit.ps
import Testing
@testable import ScreenGuard

struct DeviceStateTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func battery(_ percent: Int, power: Bool = false, charging: Bool = false) -> BatteryDeviceState {
        .init(percent: percent, externalPower: power, charging: charging, charged: percent == 100)
    }
    @Test func firstSampleUnknownRecoveryAndSleepGapOnlyEstablishBaseline() {
        var tracker = DeviceStateTracker()
        let connected = NetworkDeviceState(connected: true, interfaces: ["Wi-Fi"])
        let offline = NetworkDeviceState(connected: false, interfaces: [])
        #expect(tracker.apply(.init(date: start, network: connected, battery: battery(60))).isEmpty)
        #expect(tracker.apply(.init(date: start.addingTimeInterval(15))).isEmpty)
        #expect(tracker.apply(.init(date: start.addingTimeInterval(30), network: offline, battery: battery(15))).isEmpty)
        #expect(tracker.apply(.init(date: start.addingTimeInterval(300), network: connected, battery: battery(10))).isEmpty)
        #expect(tracker.apply(.init(date: start.addingTimeInterval(-1), network: offline)).isEmpty)
    }
    @Test func lowBatteryUsesHysteresisAndChargeChangesDoNotNotifyEveryPercent() {
        var tracker = DeviceStateTracker()
        func sample(_ percent: Int, at seconds: Double, power: Bool = false, charging: Bool = false) -> [DeviceStateChange] {
            tracker.apply(.init(date: start.addingTimeInterval(seconds), battery: battery(percent, power: power, charging: charging)))
        }
        #expect(sample(30, at: 0).isEmpty)
        #expect(sample(20, at: 15).map(\.kind) == [.batteryLow])
        #expect(sample(19, at: 30).isEmpty)
        #expect(sample(21, at: 45).isEmpty)
        #expect(sample(20, at: 60).isEmpty)
        #expect(sample(25, at: 75).isEmpty)
        #expect(sample(20, at: 90).map(\.kind) == [.batteryLow])
        #expect(sample(20, at: 105, power: true, charging: true).map(\.kind) == [.batteryChanged])
        #expect(sample(21, at: 120, power: true, charging: true).isEmpty)
    }
    @Test func networkTransitionsAndBluetoothIDsProduceRealChangesOnly() {
        var tracker = DeviceStateTracker()
        let keyboard = BluetoothDeviceState.Device(id: "test-1", name: "键盘")
        _ = tracker.apply(.init(date: start, network: .init(connected: true, interfaces: ["Wi-Fi"]),
                               bluetooth: .init(powered: true, connected: [keyboard])))
        let changes = tracker.apply(.init(date: start.addingTimeInterval(15), network: .init(connected: true, interfaces: ["有线"]),
                                         bluetooth: .init(powered: false, connected: [])))
        #expect(changes.filter { $0.kind == .networkChanged }.count == 1)
        #expect(changes.filter { $0.kind == .bluetoothChanged }.count == 2)
    }
    @Test func invalidBatteryValuesAreUnknownRatherThanZeroPercent() {
        let values: [String: Any] = [kIOPSCurrentCapacityKey: 50, kIOPSMaxCapacityKey: 100,
            kIOPSPowerSourceStateKey: kIOPSACPowerValue, kIOPSIsChargingKey: true, kIOPSIsChargedKey: false]
        #expect(DeviceStateReader.battery(values)?.percent == 50)
        var invalid = values; invalid[kIOPSMaxCapacityKey] = 0
        #expect(DeviceStateReader.battery(invalid) == nil)
        invalid = values; invalid[kIOPSCurrentCapacityKey] = -1
        #expect(DeviceStateReader.battery(invalid) == nil)
        invalid = values; invalid.removeValue(forKey: kIOPSIsChargingKey)
        #expect(DeviceStateReader.battery(invalid) == nil)
        var numeric = values; numeric[kIOPSIsChargingKey] = NSNumber(value: 0)
        numeric[kIOPSIsChargedKey] = NSNumber(value: 0)
        #expect(DeviceStateReader.battery(numeric)?.charging == false)
        numeric.removeValue(forKey: kIOPSIsChargedKey)
        #expect(DeviceStateReader.battery(numeric)?.summary == "50% · 外接电源，未充电")
        numeric[kIOPSIsChargingKey] = NSNumber(value: 42)
        #expect(DeviceStateReader.battery(numeric) == nil)
    }

    @Test func localIPChangesAreRecordedButFailedAddressReadsAreNotChanges() {
        var tracker = DeviceStateTracker()
        let first = NetworkDeviceState(connected: true, interfaces: ["有线"], addresses: ["en0：192.168.1.10"])
        let second = NetworkDeviceState(connected: true, interfaces: ["有线"], addresses: ["en0：192.168.1.11"])
        _ = tracker.apply(.init(date: start, network: first))
        let changes = tracker.apply(.init(date: start.addingTimeInterval(15), network: second))
        #expect(changes.count == 1)
        #expect(changes.first?.detail.contains("192.168.1.10") == true)
        #expect(changes.first?.detail.contains("192.168.1.11") == true)
        #expect(tracker.apply(.init(date: start.addingTimeInterval(30), network: .init(connected: true, interfaces: ["有线"]))).isEmpty)
        #expect(tracker.apply(.init(date: start.addingTimeInterval(45), network: first)).isEmpty)
        #expect(LocalNetworkAddresses.shouldInclude("192.168.1.10", family: AF_INET))
        #expect(LocalNetworkAddresses.shouldInclude("2001:db8::1", family: AF_INET6))
        #expect(!LocalNetworkAddresses.shouldInclude("127.0.0.1", family: AF_INET))
        #expect(!LocalNetworkAddresses.shouldInclude("fe80::1", family: AF_INET6))
        #expect(!LocalNetworkAddresses.shouldInclude("::1", family: AF_INET6))
    }
    @MainActor @Test func notificationsAreSeparateFromRecordingAndSceneRules() throws {
        let suite = "ScreenGuardDevices.\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let log = ActivityLogStore(fileURL: nil)
        var sends = 0
        let monitor = DeviceStateMonitor(defaults: defaults, activity: log, sender: { _, done in sends += 1; done(nil) }, allowsNotification: { _ in true })
        monitor.apply(.init(date: start, network: .init(connected: true, interfaces: ["Wi-Fi"])))
        monitor.apply(.init(date: start.addingTimeInterval(15), network: .init(connected: false, interfaces: [])))
        #expect(log.events.filter { $0.kind == .networkChanged }.count == 1)
        #expect(sends == 0)
        monitor.setNotifications("network", enabled: true)
        monitor.apply(.init(date: start.addingTimeInterval(30), network: .init(connected: true, interfaces: ["有线"])))
        #expect(sends == 1)
        let filtered = DeviceStateMonitor(defaults: defaults, activity: log, sender: { _, done in sends += 1; done(nil) }, allowsNotification: { _ in false })
        filtered.apply(.init(date: start, network: .init(connected: true, interfaces: ["Wi-Fi"])))
        filtered.apply(.init(date: start.addingTimeInterval(15), network: .init(connected: false, interfaces: [])))
        #expect(sends == 1)
    }
}
