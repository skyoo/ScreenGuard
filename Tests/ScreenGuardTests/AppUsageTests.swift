import Foundation
import Testing
@testable import ScreenGuard

struct AppUsageTests {
    private let appA = TrackedApplication(bundleID: "test.editor", name: "Editor")
    private let appB = TrackedApplication(bundleID: "test.browser", name: "Browser")
    private var calendar: Calendar { var value = Calendar(identifier: .gregorian); value.timeZone = TimeZone(identifier: "Asia/Shanghai")!; return value }
    private var start: Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 12))! }
    private func fixture(file: URL? = nil, now: Date? = nil) throws -> (AppUsageStore, UserDefaults, String) {
        let suite = "ScreenGuardAppUsage.\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        return (AppUsageStore(defaults: defaults, fileURL: file, calendar: calendar, now: now ?? start), defaults, suite)
    }

    @Test func optInExclusionsAndEligibilityPreventUnwantedCollection() throws {
        let (store, defaults, suite) = try fixture()
        defer { defaults.removePersistentDomain(forName: suite) }
        store.sample(at: start, application: appA, active: true)
        store.sample(at: start.addingTimeInterval(5), application: appA, active: true)
        #expect(store.days.isEmpty)
        store.setEnabled(true)
        #expect(store.setExclusions("test.editor") == nil)
        for offset in [10, 15] { store.sample(at: start.addingTimeInterval(Double(offset)), application: appA, active: true) }
        #expect(store.days.isEmpty)
        for offset in [20, 25] { store.sample(at: start.addingTimeInterval(Double(offset)), application: appB, active: false) }
        #expect(store.days.isEmpty)
        store.sample(at: start.addingTimeInterval(30), application: appB, active: true)
        store.sample(at: start.addingTimeInterval(35), application: appB, active: true)
        #expect(store.seconds(bundleID: appB.bundleID, on: start) == 5)
        store.sample(at: start.addingTimeInterval(40), application: nil, active: true)
        store.sample(at: start.addingTimeInterval(45), application: appB, active: true)
        #expect(store.seconds(bundleID: appB.bundleID, on: start) == 5)
        #expect(store.setExclusions("test.editor; rm -rf /") != nil)
        #expect(store.excludedBundleIDs == ["test.editor"])
    }

    @Test func appSwitchesAttributeTimeToPreviousAppAndDoNotCountIdleOrGaps() throws {
        let (store, defaults, suite) = try fixture()
        defer { defaults.removePersistentDomain(forName: suite) }
        store.setEnabled(true)
        store.sample(at: start, application: appA, active: true)
        store.sample(at: start.addingTimeInterval(5), application: appB, active: true)
        store.sample(at: start.addingTimeInterval(10), application: appB, active: true)
        store.sample(at: start.addingTimeInterval(15), application: appB, active: false)
        store.sample(at: start.addingTimeInterval(50), application: appB, active: true)
        store.interrupt()
        store.sample(at: start.addingTimeInterval(55), application: appB, active: true)
        store.sample(at: start.addingTimeInterval(54), application: appB, active: true)
        #expect(store.seconds(bundleID: appA.bundleID, on: start) == 5)
        #expect(store.seconds(bundleID: appB.bundleID, on: start) == 5)
        store.setEnabled(false)
        store.sample(at: start.addingTimeInterval(60), application: appB, active: true)
        #expect(store.seconds(bundleID: appB.bundleID, on: start) == 5)
    }

    @Test func midnightAndHourBoundariesSplitWithoutInventingOtherDays() throws {
        let (store, defaults, suite) = try fixture()
        defer { defaults.removePersistentDomain(forName: suite) }
        store.setEnabled(true)
        let midnight = calendar.startOfDay(for: start).addingTimeInterval(86_400)
        store.sample(at: midnight.addingTimeInterval(-3), application: appA, active: true)
        store.sample(at: midnight.addingTimeInterval(2), application: appA, active: true)
        #expect(store.hourlySeconds(bundleID: appA.bundleID, on: midnight.addingTimeInterval(-3))[23] == 3)
        #expect(store.hourlySeconds(bundleID: appA.bundleID, on: midnight)[0] == 2)
        let day = calendar.dateInterval(of: .day, for: midnight)!
        #expect(store.rankings(in: day).first?.seconds == 2)
        #expect(store.days.count == 2)
    }

    @Test func persistenceKeepsPrivatePermissionsAndRestartDoesNotBridgeTime() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ScreenGuardApps-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("app-usage.json")
        let (store, defaults, suite) = try fixture(file: file)
        defer { defaults.removePersistentDomain(forName: suite) }
        store.setEnabled(true)
        store.sample(at: start, application: appA, active: true)
        store.sample(at: start.addingTimeInterval(5), application: appA, active: true)
        store.flush()
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let restored = AppUsageStore(defaults: defaults, fileURL: file, calendar: calendar, now: start)
        restored.sample(at: start.addingTimeInterval(7), application: appA, active: true)
        #expect(restored.seconds(bundleID: appA.bundleID, on: start) == 5)
        #expect(restored.enabled)
    }

    @Test func corruptFileRemainsUntouchedAndReportsFailure() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ScreenGuardBrokenApps-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let corrupt = Data("{broken".utf8)
        try corrupt.write(to: file)
        let (store, defaults, suite) = try fixture(file: file)
        defer { defaults.removePersistentDomain(forName: suite) }
        store.setEnabled(true)
        store.sample(at: start, application: appA, active: true)
        store.sample(at: start.addingTimeInterval(5), application: appA, active: true)
        store.flush()
        #expect(store.saveError != nil)
        #expect(try Data(contentsOf: file) == corrupt)
    }

    @Test func retentionRankingsAndReportsUseRecordedDaysOnly() throws {
        let (store, defaults, suite) = try fixture()
        defer { defaults.removePersistentDomain(forName: suite) }
        store.setEnabled(true)
        for offset in 0...90 {
            let date = calendar.date(byAdding: .day, value: offset, to: start)!
            store.sample(at: date, application: appA, active: true)
            store.sample(at: date.addingTimeInterval(5), application: appA, active: true)
        }
        #expect(store.days.count == 90)
        #expect(store.seconds(bundleID: appA.bundleID, on: start) == 0)
        let end = calendar.date(byAdding: .day, value: 90, to: start)!
        #expect(store.currentReport(kind: .daily, now: end).contains("Editor"))
        #expect(store.currentReport(kind: .daily, now: start).contains("暂无"))
        store.setEnabled(false)
        #expect(store.currentReport(kind: .monthly, now: end).contains("采集当前已关闭"))
    }

    @MainActor @Test func periodicReportIncludesApplicationRankingAndScope() throws {
        let (apps, defaults, suite) = try fixture()
        defer { defaults.removePersistentDomain(forName: suite) }
        apps.setEnabled(true)
        apps.sample(at: start, application: appA, active: true)
        apps.sample(at: start.addingTimeInterval(5), application: appA, active: true)
        let usage = UsageStore(fileURL: nil, calendar: calendar)
        usage.sample(at: start, active: true)
        usage.sample(at: start.addingTimeInterval(5), active: true)
        let message = UsageReportFormatter.current(kind: .daily, now: start.addingTimeInterval(5), usage: usage, calendar: calendar, applications: apps)
        #expect(message?.contains("Editor") == true)
        #expect(message?.contains("前台互动") == true)
    }
}
